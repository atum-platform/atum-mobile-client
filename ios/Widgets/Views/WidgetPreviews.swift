#if DEBUG
import AtumExtensionCore
import SwiftUI
import WidgetKit

// Canvas previews from the synthetic fixtures only (widgets.md §3.7). Use the canvas
// variants for light, dark, tinted and Dynamic Type.

private enum PreviewEntries {
    static let now = WidgetFixtures.referenceDate

    static func chats(_ scenario: WidgetFixtures.Scenario, _ family: WidgetFamily) -> ChatsEntry {
        WidgetTimelineBuilder.chatsEntries(read: WidgetFixtures.read(scenario, now: now), family: family, now: now) { _, _, _ in nil }[0]
    }

    static func chat(_ scenario: WidgetFixtures.Scenario) -> ChatEntry {
        WidgetTimelineBuilder.chatEntries(read: WidgetFixtures.read(scenario, now: now), family: .systemSmall,
                                          configured: nil, now: now) { _, _, _ in nil }[0]
    }
}

#Preview("Chats small", as: .systemSmall) {
    ChatsWidget()
} timeline: {
    PreviewEntries.chats(.normal, .systemSmall)
    PreviewEntries.chats(.caughtUp, .systemSmall)
    PreviewEntries.chats(.locked, .systemSmall)
    PreviewEntries.chats(.stale, .systemSmall)
    PreviewEntries.chats(.signedOut, .systemSmall)
}

#Preview("Chats medium", as: .systemMedium) {
    ChatsWidget()
} timeline: {
    PreviewEntries.chats(.normal, .systemMedium)
    PreviewEntries.chats(.longName, .systemMedium)
    PreviewEntries.chats(.stale, .systemMedium)
    PreviewEntries.chats(.empty, .systemMedium)
}

#Preview("Chats large", as: .systemLarge) {
    ChatsWidget()
} timeline: {
    PreviewEntries.chats(.longName, .systemLarge)
    PreviewEntries.chats(.mentions, .systemLarge)
    PreviewEntries.chats(.stale, .systemLarge)
}

#Preview("Chats rectangular", as: .accessoryRectangular) {
    ChatsWidget()
} timeline: {
    PreviewEntries.chats(.capped, .accessoryRectangular)
    PreviewEntries.chats(.empty, .accessoryRectangular)
    PreviewEntries.chats(.signedOut, .accessoryRectangular)
}

#Preview("Chats circular", as: .accessoryCircular) {
    ChatsWidget()
} timeline: {
    PreviewEntries.chats(.capped, .accessoryCircular)
    PreviewEntries.chats(.caughtUp, .accessoryCircular)
}

#Preview("Chats inline", as: .accessoryInline) {
    ChatsWidget()
} timeline: {
    PreviewEntries.chats(.normal, .accessoryInline)
}

#Preview("Chat small", as: .systemSmall) {
    ChatWidget()
} timeline: {
    PreviewEntries.chat(.normal)
    PreviewEntries.chat(.locked)
    PreviewEntries.chat(.empty)
    PreviewEntries.chat(.signedOut)
}

#Preview("Voice capture", as: .content, using: WidgetFixtures.captureAttributes) {
    VoiceCaptureLiveActivity()
} contentStates: {
    WidgetFixtures.activeRecording
    WidgetFixtures.captureState(.saving)
    WidgetFixtures.captureState(.sent)
    WidgetFixtures.captureState(.savedOnPhone)
    WidgetFixtures.captureState(.failed)
}

#Preview("Voice capture island", as: .dynamicIsland(.expanded), using: WidgetFixtures.captureAttributes) {
    VoiceCaptureLiveActivity()
} contentStates: {
    WidgetFixtures.activeRecording
}
#endif
