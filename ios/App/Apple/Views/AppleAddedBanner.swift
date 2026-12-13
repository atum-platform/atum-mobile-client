import AtumChat
import SwiftUI

/// REQ-APPLE-INTEGRATIONS-01 Wave 3 (S4u): the calm on-device line after a
/// committed save ("Added to Calendar", "Added to Reminders", "Marked
/// completed in Reminders"), and the same slot's line when a prompt ran out
/// on screen (`card.expired`, `confirm.timedOut`). It sits above the
/// composer, is read once by VoiceOver, and leaves by itself.
///
/// The added lines must come from the device echo of `save(commit: true)`,
/// never from the Save tap (a save can still fail). The engine has no echo
/// hook for the UI yet: `ApplePromptPresenter.showAdded` is the seam an S4m
/// follow-up calls after `ledger.finish(.ok)`.
struct AppleAddedBanner: View {
    enum Kind: Equatable, Sendable {
        case calendar
        case reminders
        case completedReminder

        init(_ operation: AppleWritePreview.Operation) {
            switch operation {
            case .createEvent: self = .calendar
            case .createReminder: self = .reminders
            case .completeReminder: self = .completedReminder
            }
        }

        var key: AppleSourcesPendingCopy.Key {
            switch self {
            case .calendar: .addedCalendar
            case .reminders: .addedReminders
            case .completedReminder: .completedReminder
            }
        }
    }

    let design: LiveDesign
    let notice: ApplePromptPresenter.Notice

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    static func key(_ notice: ApplePromptPresenter.Notice) -> AppleSourcesPendingCopy.Key {
        switch notice {
        case let .expired(confirm): confirm ? .confirmTimedOut : .cardExpired
        case let .added(kind): kind.key
        }
    }

    /// How long the line stays.
    static let visibleFor = Duration.seconds(6)

    var body: some View {
        let text = AppleSourcesText.text(design, Self.key(notice))
        Text(text)
            .font(.footnote)
            .foregroundStyle(atum.color(.soft, scheme: scheme))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, kit.space(.s4))
            .padding(.vertical, kit.space(.s2))
            .accessibilityIdentifier("chat.apple-notice")
            .onAppear { AccessibilityNotification.Announcement(text).post() }
    }
}
