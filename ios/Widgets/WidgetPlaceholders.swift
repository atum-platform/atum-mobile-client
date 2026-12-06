import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

private struct PlaceholderEntry: TimelineEntry {
    let date: Date
}

private struct ChatsPlaceholderProvider: TimelineProvider {
    func placeholder(in context: Context) -> PlaceholderEntry {
        PlaceholderEntry(date: .now)
    }

    func getSnapshot(in context: Context, completion: @escaping (PlaceholderEntry) -> Void) {
        completion(placeholder(in: context))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PlaceholderEntry>) -> Void) {
        completion(Timeline(entries: [placeholder(in: context)], policy: .never))
    }
}

private struct ChatPlaceholderProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> PlaceholderEntry {
        PlaceholderEntry(date: .now)
    }

    func snapshot(for configuration: SelectChatIntent, in context: Context) async -> PlaceholderEntry {
        placeholder(in: context)
    }

    func timeline(for configuration: SelectChatIntent, in context: Context) async -> Timeline<PlaceholderEntry> {
        Timeline(entries: [placeholder(in: context)], policy: .never)
    }
}

struct ChatsWidget: Widget {
    static let kind = "com.atum.mobile.widget.chats"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: ChatsPlaceholderProvider()) { _ in
            Label(WidgetCopy.chats, image: "ph.chats-circle")
                .containerBackground(Color("WidgetCell"), for: .widget)
        }
        .configurationDisplayName(WidgetCopy.chats)
        .description(WidgetCopy.chatsDescription)
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryInline, .accessoryCircular, .accessoryRectangular])
    }
}

struct ChatWidget: Widget {
    static let kind = "com.atum.mobile.widget.chat"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: Self.kind, intent: SelectChatIntent.self, provider: ChatPlaceholderProvider()) { _ in
            Label(WidgetCopy.chat, image: "ph.chat-circle")
                .containerBackground(Color("WidgetCell"), for: .widget)
        }
        .configurationDisplayName(WidgetCopy.chat)
        .description(WidgetCopy.chatDescription)
        .supportedFamilies([.systemSmall, .accessoryCircular])
    }
}

struct AskAtumControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.atum.mobile.control.ask") {
            ControlWidgetButton(action: AskAtumIntent()) {
                Label(WidgetCopy.askAtum, image: "ph.chat-circle")
            }
        }
        .displayName(WidgetCopy.askAtum)
    }
}

struct VoiceCaptureControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.atum.mobile.control.voice-capture") {
            ControlWidgetButton(action: VoiceCaptureToggleIntent()) {
                Label(CaptureIntentCopy.controlName, image: "ph.microphone")
            }
        }
        .displayName(CaptureIntentCopy.controlName)
    }
}

struct VoiceCaptureLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: VoiceCaptureAttributes.self) { context in
            stopButton(for: context, fromDynamicIsland: false)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.center) {
                    stopButton(for: context, fromDynamicIsland: true)
                }
            } compactLeading: {
                Image("ph.microphone")
            } compactTrailing: {
                Text(timerInterval: context.state.startedAt...context.state.endsAt, countsDown: false)
                    .monospacedDigit()
            } minimal: {
                Image("ph.microphone")
            }
            .widgetURL(stopURL(context.attributes.captureID))
        }
    }

    private func stopButton(
        for context: ActivityViewContext<VoiceCaptureAttributes>,
        fromDynamicIsland: Bool
    ) -> some View {
        Button(intent: VoiceCaptureStopIntent(captureID: context.attributes.captureID, fromDynamicIsland: fromDynamicIsland)) {
            VStack {
                Label(CaptureIntentCopy.stopSend, image: "ph.microphone")
                Text(timerInterval: context.state.startedAt...context.state.endsAt, countsDown: false)
                    .monospacedDigit()
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
    }

    private func stopURL(_ captureID: String) -> URL? {
        guard let id = UUID(uuidString: captureID) else { return nil }
        return URL(string: "atum-capture://stop?id=\(id.uuidString.lowercased())")
    }
}
