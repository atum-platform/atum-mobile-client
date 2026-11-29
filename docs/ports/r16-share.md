# R16 iPhone share intake

Ported the target, provider loader, queue and Matrix handoff from `0f2cc2ef` and the picker from `93c98871` onto the R16 integration at `6916285a`.

## Behavior

- In Photos, Safari, Files or another iOS share sheet, choose Atum or an Atum conversation suggested by iOS. A valid suggestion comes first in Recent and starts selected. A stale suggestion opens the regular chooser. Search, select up to 20 destinations, add an optional message, and confirm. The extension queues up to 10 images, videos, files, URLs or plain-text items, at most 20 MiB per file and 64 KiB per text item or caption. Video uploads use the current composer’s Matrix file path.
- Opening Atum drains the queue through the authenticated native Matrix timeline. Shares use the current room’s membership, send power and encryption state. The roster admits joined, openable and classified chats, including active Team Space channels and fresh visible conversations. Invitations, superseded/hidden/low-priority rooms, archived or unresolved Team Space rooms, private Chief of Staff rooms, and self notes are outside this picker.
- The extension reads a bounded, credential-free roster and stages files under `AtumShare` in the shared container. Staging and manifests use complete file protection and are excluded from backup. Commit verifies the Matrix user ID, installation/store generation and destinations under the same lock used for account retirement. Sign-out removes the roster before changing custody and clears staged and committed files after success. The same generation can republish after rollback. A new generation purges the previous generation’s files even if a prior cleanup was interrupted.
- Each item/destination is journaled before SDK handoff. The app retries preparation when the foreground session or roster updates. It retains ambiguous handoffs without submitting them again and continues with other eligible targets. An unconfirmed handoff has a content-free diagnostic and stays queued until sign-out. The Matrix chat’s ordinary retry controls may be available for an SDK-owned echo.
- The app donates outgoing `INSendMessageIntent` interactions after an ordinary chat send reaches the SDK or a share is handed off. The donated ID includes the installation generation and the room ID. The donation includes recipient identity and a cached avatar or monogram. It omits the message, caption and files. The app reconciles stale groups as the picker roster changes and deletes its outgoing donations on sign-out. System ranking learns from actual sends. [Apple share-sheet suggestions](https://developer.apple.com/documentation/foundation/supporting-suggestions-in-your-app-s-share-extension)

## Integration hooks

- `AppRoot` forwards the existing live roster projection to `LiveAppModel` on change. `LiveAppModel` forwards foreground/background, reuses `LiveConversationStore.onMessageSent` for donation, and calls the share account fence/cleanup from the existing sign-out, stranded-account transition and bootstrap-resume paths.
- `ShareIntake` publishes, reconciles donations and runs `ShareQueueDelivery`. The delivery uses existing room/session and composer preparation APIs. `AttachmentPreparer.prepareFile` adds optional original name and MIME type for UUID-named staged copies. The port retains its attachment join-handle adapter in `ShareQueueDelivery`.
- The extension uses the current Kit tokens, shared Kit styles and `AvatarShapePolicy`, plus the November Phosphor subset. It uses cached notification thumbnails or Kit monograms for uncached faces. The Kit app support and app-only composites now live with the app’s design bridge so the extension can compile the shared styles independently.

## Desktop copy gaps

`scripts/generate-share-localization.py --check` verifies the 16 picker keys across the five pinned locales. The confirmation uses the exported “Open Atum” and “Done” strings. The caption field uses “Message” and the failure state uses the exported generic action failure.

The export has gaps for a share-specific title and caption prompt, queued confirmation and foreground-delivery explanation, signed-out or queue-full errors, selection-limit text, item-type labels for links and plain text, and app-side review/discard of a failed or unconfirmed share. The picker uses the closest applicable export strings or omits those labels. App-side recovery copy and controls remain a release follow-up.

## Apple setup for the private release lane

1. On team `7D5FC62RXD`, register the explicit iOS App ID `com.atum.mobile.share`. Enable **App Groups** and associate the existing `group.com.atum.mobile.shared`. The share target needs the App Groups entitlement only. The containing app carries the existing **Communication Notifications** entitlement and `NSUserActivityTypes = [INSendMessageIntent]`. The extension declares `INSendMessageIntent` in `NSExtensionAttributes.IntentsSupported`. [Apple App Groups](https://developer.apple.com/documentation/xcode/configuring-app-groups) · [Apple communication notifications](https://developer.apple.com/documentation/usernotifications/implementing-communication-notifications)
2. Create **Atum Mobile Share Development** (iOS App Development, Apple Development certificate, same device set as the existing app and notification development profiles) and **Atum Mobile Share App Store** (App Store Connect distribution, Apple Distribution certificate). Both must cover `com.atum.mobile.share` and include the shared group. The App Store profile name is wired into `ios/ExportOptions.plist`.
3. The public project uses automatic signing for `AtumShare` and supports unsigned hosted builds. For a manual archive, apply the share profile to `AtumShare` specifically in the private archive configuration, alongside the existing app and notification profiles. Verify that the archive embeds `AtumShare.appex` under `PlugIns`, that its version/build match the app, and that the signed entitlement contains the shared group. The extension bundle contains the Kit tokens, picker catalog, symbols and privacy manifest.

## Verification

Local checks use the focused SwiftPM `ShareQueueTests`, `swiftc -parse` for changed Swift files, plist/entitlement/privacy-manifest/project lint, the generated copy check and the committed-tree public guard against `origin/main`.

Hosted verification after assembly

- Run the existing unsigned `AtumMobile` simulator and device Release build with `CODE_SIGNING_ALLOWED=NO`. Check that the Release product embeds both extensions and that the share bundle carries its resources.
- Run `xcodebuild -project ios/AtumMobile.xcodeproj -scheme AtumShare -destination "$IOS_DESTINATION" -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO test` on the hosted macOS runner. It runs `ShareItemLoaderTests`, `SharePickerTests`, `ShareSuggestionsTests`, `ShareComposerModelTests` and `OutgoingShareSuggestionsTests`.
- Use a signed iPhone to verify Safari links, Photos images and videos, Files attachments and selected text through the real share sheet. Send to a personal DM, group and E2EE room. Confirm that a suggested recipient preselects, a stale suggestion falls back, the app drains after returning to the foreground, and sign-out/account switch clears the old queue and removes outgoing suggestions.

- 30 Nov 2026 (coordinator): hosted lane check 46300594688 failed to compile at `ShareIntake.swift:136` (a lazy `compactMap` captured the non-escaping `allows`). The share directory step is now eager; same rows, same order.
