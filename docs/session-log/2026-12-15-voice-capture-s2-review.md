# REQ-VOICE-CAPTURE-S2-ROOM-FIX-01 · iOS delivery review

Reviewed `f48573d8` on `292d1fe6`. The existing Matrix room proof validates
the assistant, room state and turn selection. A successful `false` is a valid
S2 room. The composer already passes that value through the native voice send.

Two regression tests failed before the review fix. An encrypted preflight
followed by an unencrypted result could submit the attachment key on both
cold and warm delivery. A held recording checked in an encrypted room could
also be released after the proof changed to unencrypted.

The preflight cache, held proposal and delivery journal now retain the E2EE
requirement for the same room. A downgrade keeps the recording local. Delivery
uses the existing retry path and confirmation stays blocked. Explicit recovery
to another room of the same assistant uses the new room's proof. Older journals
decode without the optional field and still require fresh verification.

The final send reuses the post-upload room proof and checks the active member
count, joined membership and SDK encryption state before submission. Unknown
or conflicting SDK state blocks the send. S2 still uploads ciphertext, with
the attachment key in the unencrypted Matrix message as in the composer.

Swift 6 parsing, design lint and public guard passed. A temporary isolated
Swift 6 harness type-checked the delivery and recovery paths for the iOS
simulator and ran 32 macOS XCTest cases, including 18 combinations of
membership and encryption in one test with an SDK room double. Both new
regressions passed. Full app integration and device verification remain
release checks. No build, upload or deployment was performed for the app.
