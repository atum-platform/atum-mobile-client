# 2026-12-01 · W1 widget snapshot contract

Branch `feat/widget-snapshot` starts at client revision `cf8f9489`. W1 defines the SwiftPM storage and route contract for the 1.0.1 widgets.

- `WidgetSnapshot` v2 stores the supplied authoritative `appIconCount`, including company channels, independently of the retained room marks. The store keeps the first 24 Home rows, caps names at 64 graphemes, and drops marks and face references outside that roster. Freshness comes from `observedAt` and changes at the six-hour boundary. The schema has room display metadata and no message body or preview field.
- Counts and `current` use class C protection on iOS. Identity and the 168×168 PNGs use class A. The store prepares private directories excluded from backup. It stages the bounded snapshot and atomically replaces the generation directory, preserving the previous snapshot if staging fails. Matching JSON and supplied face bytes skip the swap.
- The signed-out marker is `signed-out` and reads as a missing snapshot. `signOut()` advances the persistent epoch under the stable sibling lock, writes the marker, then removes the remaining payload. I1 calls the same `signOut()` for normal teardown, resumed teardown, an absent installation, and account transitions.
- Derive the generation with `WidgetSnapshot.generation(for:)` from the installation UUID used by `ShareAccount`. The hash input uses Foundation's canonical `uuidString`. Derive each chat key with `WidgetSnapshot.roomKey(generation:roomID:)` and each face filename with `WidgetSnapshotStore.faceFileName(identity:)`. When resolving a face from a retained identity snapshot, pass its generation to `faceURL(_:generation:)`. Widget links carry the opaque key and accept only Home and chat navigation.

## Round 2 review additions

- F1 uses `readSnapshot(includeIdentity:)` for the joined provider read. It pins the active generation for both files and rechecks the pointer before returning. When identity is unavailable or mismatched, the provider still gets valid counts. Accessory providers pass `false` to skip identity reads.
- W3 captures `ticket(for:observedAt:)` synchronously at the authoritative publication, before debounce or face work. Its default timestamp is evaluated when the caller takes the ticket. The store publishes the ticket's observation time and preserves the supplied write time separately.
- I1 keeps a `WidgetActivationStore` in the app process through `.booting`. It can hold either a parsed route or the typed Ask Atum activation. On successful restoration it binds once to the current installation generation and forwards the original creation time to the router. It discards on confirmed sign-out, replaces a pending activation on a newer one, and drops activations older than 30 seconds. The app still admits the bound action against the live session and roster.

## Plan interpretation

- The on-disk layout and API signatures follow the revision 2 contract. Directory staging supplies an atomic commit across the two JSON files and the faces. `init(root:)` replaces the widget payload directory, following the notification store's test initializer. The lock is its sibling. Identity resolution has a generation-scoped `faceURL` overload for callers holding a prior read.
- Room IDs containing delimiters round-trip through their hashes. The URL parser accepts percent-encoded characters that decode to the base64url alphabet and rejects encoded delimiters, repeated parameters, and all action routes.
- XcodeGen 2.46.0 generated a scratch project for inspection. The new files are discovered through the existing SwiftPM target and test target, so W1 has no tracked project edits. Device verification of Data Protection and cached-widget redaction belongs to the assembled widget gate.

## Verification

Source checkpoint `9cf655ab`. Swift parsing passed for all six W1 Swift files. The public guard exited 0 on the source checkpoint.

The default and serial SwiftPM runs of `ios` were interrupted during build preparation or compilation after the host began swapping heavily. A separate scratch harness using the W1 sources, their storage helpers, and the 22 test cases stalled while preparing its manifest. Zero XCTest cases ran in these attempts. The on-host test result is pending.

```sh
TMPDIR="$PWD/.build/tmp" swift test --package-path ios --cache-path "$SWIFTPM_CACHE" \
  --scratch-path "$PWD/.build/widget-native" --build-system native --jobs 1 \
  --manifest-cache local -debug-info-format none -Xswiftc -disable-batch-mode
python3 scripts/public_guard.py --base origin/main --head HEAD
```
