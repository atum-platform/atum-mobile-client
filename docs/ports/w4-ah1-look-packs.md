# iPhone look pack engine

W4-AH1 provides the read, write, and render-data seams for the chat transcript,
background picker, and app side panel. The views still need to consume them.
The desktop reader baseline is [59e8b58](https://github.com/atum-platform/atum-desktop/blob/59e8b581101b402f8f944e58d8ee79d076f38780/apps/desktop/shared/look-pack.ts).
Bubble behavior uses [desktop PR #188](https://github.com/atum-platform/atum-desktop/pull/188)
at `d5836e1c630197bead634292870c47a5887c53c3`.

## Native integration

| Surface | Existing entry point and decision |
| --- | --- |
| Catalog and manifest | [AppCatalog.swift](../../ios/Sources/AtumNativeAPI/AppCatalog.swift) and [AppOnboarding.swift](../../ios/Sources/AtumNativeAPI/AppOnboarding.swift) decode `descriptor.look` as optional presentation. A supplied catalog projection takes precedence, including an explicit null. A matching-version manifest can supply the pack for any surfaced app whose catalog entry omits the field. Catalog refreshes carry a monotonic revision through roster and manifest publication. Panel reads and prefetches also share per-app manifest ordering. The catalog stays on `atum.app-catalog/1`, which the platform augments for negotiated requests. |
| App side panel | [AppPanelPages.swift](../../ios/Sources/AtumNativeAPI/AppPanelPages.swift) still owns panel pages and launch checks. [LookResolver.appPanel](../../ios/Sources/AtumNativeAPI/ResolvedLook.swift) puts the declared panel background first, then chrome, with each one's ink ramp. It resolves the opaque page base and computes its light or dark tone from relative luminance. |
| Domain HTTP | [NativeDomainClient.swift](../../ios/Sources/AtumNativeAPI/NativeDomainClient.swift) advertises `X-Atum-Look-Pack: 1` on the existing catalog and manifest reads and `GET /api/matrix/v1/looks/gallery`. The optional gallery loads independently and keeps its last good result across transient failures and absent capability. The package reuses the bounded, redirect-refusing transport for the credential-free `GET /api/matrix/v1/look-assets/{sha256}`. |
| Image cache | [MatrixAvatarThumbnailCache.swift](../../ios/App/Chat/Media/MatrixAvatarThumbnailCache.swift) and [LookAssets.swift](../../ios/Sources/AtumNativeAPI/LookAssets.swift) use separate instances of the extracted [AccountImageByteCache.swift](../../ios/Sources/AtumNativeAPI/AccountImageByteCache.swift). Look bytes are cached in memory after verification. The cache clears on account teardown and rejects results from an expired scope. The existing avatar adapter still uses the SDK-owned persistent Matrix media cache underneath. |
| Matrix read and write | [LiveMatrixSession.swift](../../ios/App/LiveMatrixSession.swift) reads the pinned SDK's `Room.accountDataRaw` for `io.atum.chat.look`. The SDK Swift pin exposes typed listeners for standard events, with neither a writable room account-data API nor a custom-event callback. While a chat is open, the phone uses the pinned room-list service to add that room to Sliding Sync. The service enables the account-data extension and the observer follows the local cache every two seconds. The writer shares the private-title homeserver `PUT`, using the active SDK session and a joined room. A successful server write waits for sync to publish the selection. The model serializes local writes by refusing a second in-flight write to the same room. Closing the chat or retiring the sync session cancels observation and removes the room subscription. Reopening the same room on that service waits for the prior removal. |
| Session and authority | [LiveAppModel.swift](../../ios/App/LiveAppModel.swift) uses the signed-in installation and current Matrix session. Room identity requires a joined direct chat with exactly the owner and a catalog bot. Look choices never grant app launch or bot identity. |

Platform route details are in [Look Packs operations](https://github.com/atum-platform/atum-platform/blob/3db2a1f793c389a347357e09b70a2387957e55cb/docs/operations/look-packs.md#http-and-catalog-surfaces).
SDK evidence is in [the pinned generated client and room API](https://github.com/atum-platform/atum-matrix-rust-components-swift/blob/66c18d378d44d9ad61946f08b926514cccb14fb5/Sources/MatrixRustSDK/matrix_sdk_ffi.swift#L1319-L1328),
[room-list subscription methods](https://github.com/atum-platform/atum-matrix-rust-components-swift/blob/66c18d378d44d9ad61946f08b926514cccb14fb5/Sources/MatrixRustSDK/matrix_sdk_ffi.swift#L13900-L13910),
[the callback's event enum](https://github.com/atum-platform/atum-matrix-rust-components-swift/blob/66c18d378d44d9ad61946f08b926514cccb14fb5/Sources/MatrixRustSDK/matrix_sdk_ffi.swift#L41955-L41988),
and [room-list sync setup](https://github.com/matrix-org/matrix-rust-sdk/blob/97a1589b70bd122c1d66e0d68ea008d8554076a5/crates/matrix-sdk-ui/src/room_list_service/mod.rs#L164-L169).

## Rendering decisions

- The consumer strips additive fields at open points and retains the desktop reader's exact-field subobjects. Invalid chat tokens drop independently. One invalid layer drops all layers for that appearance and preserves the pinned base. The same base fallback applies when one layer has no supported phone raster or its bytes fail verification or its thumbnail cannot decode. Dark ground and accent fall back to their light declarations when the dark values are absent.
- A room's selection changes its background. Bubble identity stays with the integrated app in that direct chat. Its declared owner and app fills, text, border, and logical bottom-tail corners are available unchanged. A selected background with no identity bubble tokens uses opaque Atum Kit bubbles in the ground's tone. It uses `bubbleOwn/onBubbleOwn` for the owner and `sunk/ink` for the app side. A plain room without an identity projection keeps the ordinary phone transcript style.
- The resolver maps system sans and Be Vietnam Pro to Atum Kit's Dynamic Type system sans. It maps system serif and Literata to the Dynamic Type system serif. The phone has no bundled Be Vietnam Pro or Literata faces. Radius names align with [AtumKit.Radius](../../ios/App/DesignSystem/AtumKit.swift#L67), and a declared tail shrinks the corresponding logical bottom corner to `xs`.
- Full-size imagery picks the largest supported WebP or PNG declared for `full`. Picker previews prefer the declared WebP `thumb`, with PNG `thumb` as fallback. The decoder recognizes the SVG descriptor and inventories the frozen vector. The phone refuses all remote SVG bytes before ImageIO and refuses SVG mislabeled as raster. Raster admission requires the declared MIME, bounded response size, matching SHA-256 and exact byte count, matching native format and dimensions, and one complete image.
- A serial decoder runs ImageIO off the main actor and eagerly decodes each ground to the requested viewport in device pixels. The viewport area is capped at four megapixels, split across the layers, and the viewport’s longest edge caps each thumbnail. The cache retains verified compressed bytes. The materializer only publishes a complete set of decoded images.
- The pinned phone dependencies in [project.yml](../../ios/project.yml#L7) include no runtime SVG renderer. A host ImageIO probe returned WebP support, no SVG image source, and complete native reads for the 1×1 raster test assets. Apple's asset catalog handles bundled vectors at build time. With no supported safe iOS runtime path identified for these remote vectors, vector-only layers use the pinned base. [Apple ImageIO source formats](https://developer.apple.com/documentation/imageio/cgimagesourcecopytypeidentifiers) · [Apple asset catalogs](https://developer.apple.com/documentation/xcode/adding-images-to-your-xcode-project)

## UI handoff

- `LiveAppModel.conversationLook(roomID:appearance:selection:)` returns the active selection, resolved ground, exact bubble projection, accent and phone font choices. To preview the Default tile, pass `.default` as the selection override.
- `LiveAppModel.chatLookChoices(atumTitle:)` lists gallery choices before app choices, dedupes by pack ID, and localizes names in the desktop order. The picker adds the Default tile. Frozen `.none` values are still read and writable. Desktop's current picker only offers Default and published packs.
- `LookResolver.preview(_:appearance:use:)` resolves a thumbnail. `LiveAppModel.materializeLookGround(_:viewportPixels:)` returns decoded `CGImage` layers or the plain pinned base. Pass the view’s size in points multiplied by the display scale. Bind the load to the view task so it cancels when the ground or viewport changes.
- `LiveAppModel.setConversationLook(roomID:selection:)` sends an explicit v1 selection and returns whether the active Matrix session accepted it. The observable model follows the sync echo and subsequent desktop edits. `LiveAppModel.appPanelLook(roomID:appearance:)` exposes the independent app-panel ground and page treatment.
- Import the desktop chat-copy keys `background`, `backgroundDefault`, `backgroundAtum`, `backgroundApps`, `backgroundPrivate`, and `backgroundSaveFailed`. The picker dismisses with `common.close`. The parent conversation menu's accessibility label uses `conversationOptions`. [Desktop chat copy](https://github.com/atum-platform/atum-desktop/blob/59e8b581101b402f8f944e58d8ee79d076f38780/apps/desktop/src/matrix/chat-copy.ts#L93-L101) · [Desktop picker](https://github.com/atum-platform/atum-desktop/blob/59e8b581101b402f8f944e58d8ee79d076f38780/apps/desktop/src/matrix/look/look-picker.tsx#L290-L325)

## Verification and open items

The Swift suites port the desktop reader conformance cases and cover the
unknown app submission, frozen hashes, SVG refusal, native raster validation,
the bounded asset route, account-scope teardown, strict Matrix content,
remote changes through a simulated SDK cache, and the resolver's bubble and
panel paths. The fixture directory is a byte-for-byte copy of the desktop
bundle with its upstream README and checksum pin.

Review round 2 adds a twelve-megapixel source and two-layer viewport budget
check, corrupt-layer and thumbnail-rejection fallback checks, an interleaved
catalog-withdrawal test, and room subscription and release tests. The native
package and focused XCTest sources passed direct Swift type-checks. The changed
app sources passed Swift parsing. The native SwiftPM builder ran `LookPackTests`,
`LookAssetTests`, `RoomLookTests` and `NativeDomainClientTests` under the shared
build lock with two jobs. All 137 tests passed and SwiftPM exited 0. The public
guard also exited 0 on the implementation commit.

The physical iPhone path remains unverified. It needs a signed-in desktop/phone
pair to confirm how quickly the selected room's sync cache reflects updates in
both directions, and the UI lane to check the exact bubbles, native font
fallbacks, Moon raster composition, and panel tint. The application target
will need its normal hosted build.
