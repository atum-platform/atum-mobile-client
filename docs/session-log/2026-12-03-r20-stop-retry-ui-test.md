# r20 composer Stop retry UI test

[UI shard 2 on `7166bac6`](https://github.com/atum-platform/atum-mobile-client/actions/runs/47066561116) reached the enabled Stop and the refusal band in `testAFailedStopComesBackAndTheRetryResendsTheSameRequest`. XCTest synthesized the second tap at 24.27 s. Subsequent accessibility queries still found `composer.turn`, so the confirmation assertion failed before the test read the final request probe. The log does not establish whether the app received the second request.

The same job's zero-frame hit-point error involved the disabled “Đang dừng…” capsule during the deliberate second tap in `testStopWhileWorkingThenStopped`. XCTest retried that action and that method passed. Both composer buttons export `composer.stop`, so a query by identifier alone can resolve either control.

The refusal test now uses a button query that includes the “Dừng” label and checks that the control is enabled and hittable immediately before each tap. The refusal band retains the previous combined eight-second wait budget. After the single retry tap, the test requires a second probe entry before checking that the band clears and the glyph becomes disabled. It still requires exactly two entries for the same event and request ID. The app and scripted route are unchanged.

Local verification parsed the UI test source, type-checked the changed method against the iOS simulator XCTest SDK, and exercised the scripted `failed-then-stopped` route with the Stop controller in a focused host fixture. The fixture confirmed the refused notice, two requests with identical event and request IDs, and the disabled control after confirmation. The coordinator's next simulator run must verify the actual tap and UI. A missing second probe entry will report a dispatch failure. A present entry with a stale refusal band will identify the confirmation or presentation path for follow-up.

At assembly, the first-response wait was tightened to observe the refusal label and the single recorded request together. A transient status band cannot satisfy that assertion.
