# REQ-MOBILE-10X-LEANDOWN-01 · Slice 8 review

Reviewed the extension split in 13c9a76e against 1212628c. The app test
target is outside SwiftPM. Its sign-out fixture failed to compile because
`@testable import AtumNativeAPI` did not expose the moved
`MatrixKeychainReading` protocol. Link AtumExtensionCore directly and import
it with test access in the fixture and the two suites that construct
installation markers and custody records. No production visibility changes.

The new queue-cap test could deadlock if its third call entered the queue
before the second task ran. It now waits for the actor's queue count with
a deadline and finishes the holder's stream on exit.

The focused core tests passed. Swift 6 simulator checks covered the
sign-out fixture, moved test-only APIs, diamond imports, shared sources,
UI tests, three Debug and Release extensions and their test sources.
The notification checks used the pinned Matrix Swift sources and
checksum-verified simulator headers. The installed SDK is 27.2 with an
iOS 26.0 deployment target. SwiftPM modules emit in the package's Swift 5
language mode. Forcing Swift 6 module emission separately reproduces a
pre-existing nonisolated deinitializer error in OwnerTimeZone.swift on main.

All six required bundle paths remain in the project. Resource-only fixtures
with and without Chat and NativeAPI bundles in the plugins gave identical
verifier output. Both passed the bundle count and exceeded the frozen
`withdraw` limit (142 vs 99) in unchanged AtumDesign resources. Keep the
baseline intact and check the exact signed IPA before upload. No archive,
binary-size measurement or runtime memory measurement was made here.
