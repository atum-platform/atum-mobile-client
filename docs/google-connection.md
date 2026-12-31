# Google connection on iPhone

Settings › Connections › Google shows what `GET /google/status` reports
(`atum.google-connection/1`). The phone never infers a finished disconnect.

## Unfinished disconnect

`attention` with the reason `revocation_unknown` means Atum could not confirm
that Google closed the grant. The row says so and offers only Disconnect,
including after a refresh or a relaunch. Connecting again waits until the
server reports `disconnected`. Every retry asks for confirmation. Other
`attention` reasons still offer Reconnect and Disconnect.

## After a disconnect request

The store requests one disconnect and then reads the status once. The shared
transport can refresh authentication and replay once on 401. An uncertain
outcome never triggers an automatic retry of the mutation.

| Result | Row |
| --- | --- |
| The revision moved | The status the server has now. |
| The revision did not move, and the request failed | The same status and the failure line. |
| The read failed too | "Atum couldn’t confirm the disconnect" and Try again, which only reads. The old revision is dropped. |
| Terminal 401 after transport authentication handling | Drop the old status and offer only Try again, with no extra read. |

A 409 is a stale revision, and a 403 is a refusal rather than an outage. A
refused status read removes the connection details from the row. If the account
changes while a request is out, its late result is ignored.

A refused Connect or Reconnect (403 or terminal 401) drops the cached actions.
On a 409 the phone discards the old offer before reading status once. If that
read fails, only Try again remains until a fresh status arrives.

Tests: `ios/Tests/AtumNativeAPI/GooglePresentationTests.swift` and
`GoogleConnectionsAndProposalsTests.swift`.
