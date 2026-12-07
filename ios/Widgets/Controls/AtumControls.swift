import AppIntents
import SwiftUI
import WidgetKit

/// Control Center, Lock Screen and Action button: opens the Atum chat with the composer
/// focused (widgets.md §3.6). It never records or sends anything.
struct AskAtumControl: ControlWidget {
    nonisolated static let kind = "com.atum.mobile.control.ask"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: AskAtumIntent()) {
                Label(WidgetCopy.askAtum, image: WidgetGlyph.chat.rawValue)
            }
        }
        .displayName(WidgetCopy.askAtum)
        .description(WidgetCopy.chatDescription)
    }
}

/// The one Record control (action-button-voice.md §3.2): starts routed capture, or stops and
/// sends the current one. `perform()` runs in the app; the extension never records.
struct VoiceCaptureControl: ControlWidget {
    nonisolated static let kind = "com.atum.mobile.control.voice-capture"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: VoiceCaptureToggleIntent()) {
                Label(CaptureIntentCopy.controlName, image: WidgetGlyph.microphone.rawValue)
            }
        }
        .displayName(CaptureIntentCopy.controlName)
    }
}
