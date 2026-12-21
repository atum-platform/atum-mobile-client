# Personal Work browser session review

REQ-MOBILE-WORK-GRAFT-NAV-01 Part B, local review of 17d5c9cf.

## Contract and access

The shell's mobile-sync handler (a2a98fef0) takes MAS bearer requests for
hosts and assertions. It can also return caller_denied. The desktop exchange
(4dda39a37c) returns bootstrapToken. The Work browser-session handler reads
credential and sets a host-only session cookie, sometimes suffixed by the
server port or instance. No phone registration or approval key is needed.
The existing beta, personal space and negotiated work_relay checks control
the tab. Losing access clears the bound store. A replacement /me generation
triggers a rebind even if the tab stays visible across two updates.

## Fixes and verification

- Reuse the bounded native URLSession operation without MAS authorization for
  both tunnel POSTs. Check target identity and enrollment before exchange and
  check the returned environment before passing the one-time credential on.
- Foundation parses combined Set-Cookie fields. Transfer only live, secure,
  HTTP-only, SameSite=Lax Work session cookies scoped to the tunnel and root
  path. Await WebKit installation before loading. A write finishing after
  teardown is deleted from that session's nonpersistent store.
- Check navigation actions and responses. Apply the app's link policy before
  opening external links. Only the current session can report a failure or
  refresh. A document redirect and a concurrent SPA transition to /pair
  share one retry. An explicit retry starts a new attempt.
- Regression coverage includes folded cookie fields, hostile origins, wrong
  target and environment, duplicate expiry, cancellation and wire headers.
  All 12 focused mobile-sync tests passed. Swift 6 Simulator checks use the native sources, view and tests with a
  focused app harness for the gate, binding and tab. The other app and UI
  tests received source review and syntax checks only. The broader Swift 6
  module build exposed an existing MASHTTP isolation error outside this diff.
- Release handoff should exercise initial document, ticket and socket access
  on a live Mac, switch Macs and accounts, and exercise a forced expiry.
  No live account, device test or release action was part of this pass.
