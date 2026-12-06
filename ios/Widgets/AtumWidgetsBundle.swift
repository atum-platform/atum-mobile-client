import SwiftUI
import WidgetKit

@main
struct AtumWidgetsBundle: WidgetBundle {
    var body: some Widget {
        ChatsWidget()
        ChatWidget()
        AskAtumControl()
        VoiceCaptureControl()
        VoiceCaptureLiveActivity()
    }
}
