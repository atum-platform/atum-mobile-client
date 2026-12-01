# 1.0.1 widget and voice capture foundation

## Shared contract checkpoint

The app and widget extension share the typed Ask Atum destination, Chat widget
configuration, capture start/stop intents, and ActivityKit attributes. The iOS
SDK supplies the intent and activity protocols. App integration registers the
`AtumWidgetNavigating` and `VoiceCaptureControlling` implementations. The widget
extension compiles the same intent metadata with inert handlers.

The capture controller implements `toggle(source: CaptureSource)` and
`stopAndSend(captureID: UUID, trigger: StopTrigger)` on the main actor.
The capture intents allow execution while locked. The default toggle source is
`.control` because iOS uses the same control for the Action button and Control
Center. The app shortcut supplies `.shortcut`. The Stop intent accepts a UUID
string and distinguishes the Lock Screen card from the expanded Dynamic Island.
The real chat picker query follows the generation-consistent snapshot store.

Verification at this checkpoint: all three shared Swift files passed
`swiftc -typecheck -swift-version 6 -target arm64-apple-ios26.0` against the
iPhoneOS 27.0 SDK.
