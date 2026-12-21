# Slice 6 HTTP transport review

REQ-MOBILE-10X-LEANDOWN-01, local review of 3cdfc6e7.

- Keep pooled sessions separate by timeout, connectivity and session-level authentication policy. URLSession's serial delegate queue owns response, chunk and terminal callbacks. Cancellation requests task cancellation, with one continuation handoff and cleanup after any in-progress staging callback. Only private protocol-test sessions are invalidated.
- Enforce the body limit before delivering streamed chunks. Drive still checks the selected file size and ETag and allows small error documents on tiny downloads. Company Work uses URLSession.AsyncBytes to enforce the 1 MiB limit during receipt while preserving HTTPURLResponse and URL error mapping.
- Share the underlying Drive authorization result through MobileSharedFlight for each rejected credential. Each caller maps failures to its own error type. The standalone grant uses rejection-aware renewal so a late 401 can reuse a successor. Capture rechecks the active binding at task dispatch.
- Validate Matrix path escapes before assigning percentEncodedPath and check decoded separators for traversal. Keep the existing Matrix base path and opaque query encoding.

The focused transport, Drive write and Mobile Work run passed 82 tests. A local URLProtocol probe also checked Company Work at its exact limit and above it with and without a declared length. Swift 6 Simulator checks use the pinned Matrix bindings and headers, with empty Sentry and Textual modules for unrelated app imports. The full package uses its declared Swift 5 language mode. Forcing Swift 6 on all package sources separately surfaces pre-existing isolation errors in MASHTTP, OwnerTimeZone and OIDCSignIn.

The coordinator owns integration and release verification. No push, CI or deployment in this review.
