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

At this checkpoint, all three shared Swift files passed
`swiftc -typecheck -swift-version 6 -target arm64-apple-ios26.0` against the
iPhoneOS 27.0 SDK.

## Extension and signing

`AtumWidgets` is embedded in the app and uses the shared App Group. Its bundle
contains two placeholder widgets, two controls, and a voice capture Live
Activity. The extension links AtumNativeAPI and AtumChat. The test scheme runs a
hostless smoke test, and carries the token fixtures and Atum Kit resolver for
the UI lane's palette comparison. The app declares the widget and capture URL
schemes, Live Activity support, and the audio and processing background modes.
The capture intent logs mark app-process entry for the device gate.

The generated project uses XcodeGen 2.46.0. The Debug configuration expects
`Atum Mobile Widgets Development`. Release and the export plist expect
`Atum Mobile Widgets App Store`. The signing lane owns profile installation.

## Copy, privacy, and remaining verification

The asset generator maps light and dark roles through the same Atum Kit token
names as the app and copies five Phosphor symbolsets verbatim. The copy
generators project the pinned design export into target-local string catalogs.
The six reused widget strings already come from the export in all five
locales. The new strings use English and Vietnamese placeholders tied to the
current export manifest. After the wave 5a import, regenerate both tables and
require five translated locales, with Simplified Chinese mapped to
`zh-Hans`. An incomplete import fails generation.

The widget copy generator validates ordered format arguments and preserves the
export's English singular and plural variants for `unreadCount`,
`a11yChatsUnread`, and `a11yNamedUnread`. The named label takes a chat name
followed by the unread count. Its English and Vietnamese placeholders allow
generation on the current pin.

Python verification passed 13 generator tests and both localization drift
checks on the current pin. Generation against the committed Wave 5a export at
`28a51aa0` produced 17 widget keys across five locales and retained the
English plural substitutions for all three unread labels.

The capture table generator is `scripts/generate-voice-localization.py`.
The public guard reserves script paths containing `capture`.

The widget placeholders contain no chat identity. The UI lane owns the real
widget layouts and the generation-aware picker. Complete file protection
covers future identity reads. The accepted Today View exception is that
WidgetKit may retain an unlocked render through lock, depending on the user's
settings. The device gate checks that case visually and in accessibility
output. Lock Screen accessory families and StandBy require layouts without
identity data.

Local verification covered 11 generator tests, the three generator drift
checks, six existing iOS project regression tests, workflow lint, plist lint,
and the generated scheme and target membership. The Swift sources were
type-checked against the iPhoneOS SDK. The smoke test is in the Xcode test
bundle. The Swift package has no F0 sources or tests.

The first shared-types commit is `1dc72220`. The lane branched from `cf8f9489`.
The coordinator should apply the lane to the assembly base and regenerate the
project there. The hosted `AtumWidgets:AtumWidgetsTests` run must execute at
least one test. The coordinator also owns the gallery screenshots and the
signed device check of capture execution and stop gestures.
