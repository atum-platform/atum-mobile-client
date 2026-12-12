import AtumChat
import Foundation
import Observation
import SwiftUI

// REQ-APPLE-INTEGRATIONS-01 Wave 3 (S4u): what the Apple views share. The
// engine (`AppleSourcesEngine`, S4m) stays the only owner of state and of
// the prompt queue; this file only reads it and answers prompts through
// `ApplePromptQueue.resolve`.
//
// - `AppleSourcesText`: Neon's locked C0 words, the export first.
// - `\.atumAppleSources`: the engine, installed by `AppRoot` only while
//   `AppleSourcesFeatureFlag` is on. Nil hides every Apple surface.
// - `AppleConsentFlow`: third-party AI consent always comes before the Apple
//   disclosure's Allow, and so before any iOS permission dialog.
// - `ApplePromptPresenter`: which prompt the person answered, and the calm
//   "timed out" line when one ran out on screen.

/// The Apple words: the pinned export's value once it carries the key, else
/// the locked pending table (`AppleSourcesPendingCopy`).
@MainActor
enum AppleSourcesText {
    // PENDING-COPY:shared.matrix-phone-apple-sources-copy.copy.* (C0 sections B–H)
    static func text(_ design: LiveDesign, _ key: AppleSourcesPendingCopy.Key) -> String {
        AppleSourcesPendingCopy.text(key, locale: design.locale) { exportKey in
            design.copy.contains(exportKey) ? design.text(exportKey) : nil
        }
    }

    /// `card.denied` with the localized source title.
    static func denied(_ design: LiveDesign, _ source: AppleSource) -> String {
        AppleSourcesPendingCopy.fill(text(design, .cardDenied),
                                     source: text(design, AppleSourcesPendingCopy.rowTitle(source)))
    }
}

extension EnvironmentValues {
    /// The Apple sources engine while `AppleSourcesFeatureFlag` is on; nil in
    /// Release builds, so no Apple row, card or sheet exists there.
    @Entry var atumAppleSources: AppleSourcesEngine? = nil
}

/// The order of the contextual consent (audit F4 §3.2, C0 §6 #5).
enum AppleConsentFlow {
    enum Step: Equatable, Sendable {
        /// Third-party AI consent is off: its prerequisite shows first.
        case aiConsent
        /// The Apple disclosure with Allow and Not now.
        case disclosure
    }

    /// Read live, not from the prompt's `requiresAIConsentFirst`: consent can
    /// be granted or withdrawn while the sheet is up.
    static func step(aiConsentGranted: Bool) -> Step {
        aiConsentGranted ? .disclosure : .aiConsent
    }

    /// Allow on the disclosure. Never `.allowed` (which may raise the iOS
    /// dialog) while third-party AI consent is off.
    static func allowOutcome(aiConsentGranted: Bool) -> ApplePromptOutcome? {
        aiConsentGranted ? .allowed : nil
    }
}

/// Which Apple prompt this screen shows, which ones the person answered, and
/// the one calm line left after a prompt ran out on screen.
@MainActor
@Observable
final class ApplePromptPresenter {
    enum Notice: Equatable, Sendable {
        /// `card.expired` (a consent card) or `confirm.timedOut` (a confirm sheet).
        case expired(confirm: Bool)
        case added(AppleAddedBanner.Kind)
    }

    /// The line under the transcript, if any.
    private(set) var notice: Notice?
    /// The consent prompt whose disclosure sheet is open (the card's Allow).
    var disclosurePromptID: UUID?

    @ObservationIgnored private var shown: (id: UUID, confirm: Bool, since: Date)?
    @ObservationIgnored private var answered: Set<UUID> = []
    @ObservationIgnored private let deadline: TimeInterval
    @ObservationIgnored private let now: @MainActor () -> Date

    init(deadline: Duration = ApplePromptQueue.deadline, now: @escaping @MainActor () -> Date = { Date() }) {
        let parts = deadline.components
        self.deadline = TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
        self.now = now
    }

    /// The person's answer: recorded, then handed to the queue.
    func answer(_ queue: ApplePromptQueue, id: UUID, _ outcome: ApplePromptOutcome) {
        answered.insert(id)
        if disclosurePromptID == id { disclosurePromptID = nil }
        queue.resolve(id: id, outcome: outcome)
    }

    /// Call whenever `ApplePromptQueue.active` changes. A prompt that leaves
    /// unanswered after a full deadline on screen ran out: the calm line
    /// shows. Anything earlier was Stop, a remote cancel or the background,
    /// and leaves no line (a prompt that waited behind another may also time
    /// out sooner; it leaves silently rather than risk a wrong line).
    func observe(active: ApplePrompt?) {
        if let shown, shown.id != active?.id {
            if !answered.contains(shown.id), now().timeIntervalSince(shown.since) >= deadline - 1 {
                notice = .expired(confirm: shown.confirm)
            }
            answered.remove(shown.id)
            if disclosurePromptID == shown.id { disclosurePromptID = nil }
            self.shown = nil
        }
        guard let active, shown?.id != active.id else { return }
        let confirm = if case .confirm = active { true } else { false }
        shown = (active.id, confirm, now())
    }

    /// The prompt whose sheet is on screen (set by the sheet's `onAppear`).
    @ObservationIgnored var sheetPromptID: UUID?

    /// The sheet left. Only a swipe down on the prompt that is still active
    /// and unanswered counts as an answer: a confirm or the picker answers
    /// `.dismissed` (nothing is saved or sent); the disclosure just closes
    /// and the card stays. A sheet closed because its prompt finished, or
    /// replaced by the next one, changes nothing.
    func sheetDismissed(_ queue: ApplePromptQueue) {
        defer { sheetPromptID = nil }
        guard let id = sheetPromptID, let active = queue.active, active.id == id, !answered.contains(id) else {
            return
        }
        if case .consent = active {
            if disclosurePromptID == id { disclosurePromptID = nil }
        } else {
            answer(queue, id: id, .dismissed)
        }
    }

    /// The device echo of a committed save (`AppleAddedBanner`).
    func showAdded(_ kind: AppleAddedBanner.Kind) {
        notice = .added(kind)
    }

    func clearNotice() {
        notice = nil
    }
}

/// One Settings row turning on: its disclosure sheet is open.
struct AppleSourceConsentRequest: Identifiable, Equatable {
    let source: AppleSource
    var id: String { source.rawValue }
}

/// What a Settings › Connections › Apple row does (S4u).
enum AppleSourcesSettingsPolicy {
    enum SwitchAction: Equatable {
        /// On: the disclosure first; its Allow calls `setSwitch(on: true)`.
        case showDisclosure
        /// Off: at once, no question.
        case turnOff
    }

    enum FollowUp: Equatable {
        /// "Needs permission" after iOS was asked: the app's page in iOS
        /// Settings (the only deep link iOS allows).
        case openSettings
        /// Contacts under iOS limited access: `ContactAccessButton`.
        case addContacts
        /// Screen Time or device management.
        case restricted
    }

    /// The switch shows the person's choice; the state word shows iOS's.
    static func isOn(_ state: AppleSourceUIState) -> Bool {
        state != .off
    }

    static func toggle(to on: Bool) -> SwitchAction {
        on ? .showDisclosure : .turnOff
    }

    static func followUp(_ state: AppleSourceUIState, authorization: AppleSourceAuthorization,
                         source: AppleSource) -> FollowUp? {
        switch state {
        // Not asked yet (the dialog was never answered): turning the switch
        // off and on asks again; iOS Settings has no row for it yet.
        case .needsPermission: authorization == .notDetermined ? nil : .openSettings
        case .limited: source == .contacts ? .addContacts : nil
        case .restricted: .restricted
        case .off, .on: nil
        }
    }
}
