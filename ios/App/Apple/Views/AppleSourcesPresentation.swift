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
// - `ApplePromptPresenter`: the prompt of this chat's room, its answers, and
//   the calm "timed out" line when one ran out on screen.

/// The Apple words: the pinned export's value once it carries the key, else
/// the locked pending table (`AppleSourcesPendingCopy`).
@MainActor
enum AppleSourcesText {
    // PENDING-COPY:shared.matrix-phone-apple-sources-copy.copy.* (C0 sections B–H)
    static func text(_ design: LiveDesign, _ key: AppleSourcesPendingCopy.Key) -> String {
        AppleSourcesPendingCopy.text(key, locale: design.locale) { exportKey in
            // `card.denied` takes the source title: only `denied(_:_:)` reads its export.
            key != .cardDenied && design.copy.contains(exportKey) ? design.text(exportKey) : nil
        }
    }

    /// `card.denied` with the localized source title. The export renders it
    /// with the title as its one argument (`{source}`), never without it.
    static func denied(_ design: LiveDesign, _ source: AppleSource) -> String {
        AppleSourcesPendingCopy.denied(source: text(design, AppleSourcesPendingCopy.rowTitle(source)),
                                       locale: design.locale) { exportKey, words in
            design.copy.contains(exportKey) ? design.text(exportKey, words: words) : nil
        }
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

/// Which Apple prompt this chat shows and the one calm line left after a
/// prompt ran out on screen. Every call names the chat's room: a prompt
/// belongs to the assistant room of the request that raised it, and no other
/// chat shows or answers it (Sol R1 P1 #3).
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
    /// The non-blocking in-chat recovery card when an enabled source has OS
    /// permission denied (`.openSettings` -> `card.denied`).
    private(set) var deniedSource: AppleSource?
    /// The consent prompt whose disclosure sheet is open (the card's Allow).
    var disclosurePromptID: UUID?

    @ObservationIgnored private var shown: (id: UUID, confirm: Bool)?
    @ObservationIgnored private var lastHandledSaveID: UUID?
    @ObservationIgnored private var lastHandledDeniedID: UUID?

    init() {}

    func clearRoomState() {
        shown = nil
        sheetPromptID = nil
        disclosurePromptID = nil
        clearNotice()
        clearDeniedSource()
    }

    func visibleNotice(in roomID: String, save: AppleCommittedSaveEvent?) -> Notice? {
        if case .added = notice {
            guard let save, save.id == lastHandledSaveID, save.roomID == roomID else { return nil }
        }
        return notice
    }

    func visibleDenial(in roomID: String, denial: AppleDeniedSourceNotice?) -> AppleSource? {
        guard let denial, denial.id == lastHandledDeniedID, denial.roomID == roomID else { return nil }
        return deniedSource
    }

    /// The prompt this chat shows: the queue's active one, only when it
    /// belongs to `roomID`.
    func prompt(_ queue: ApplePromptQueue, room roomID: String) -> ApplePrompt? {
        queue.active(inRoom: roomID)
    }

    /// The person's answer, handed to the queue. Ignored unless the prompt
    /// still waits and belongs to this chat's room.
    func answer(_ queue: ApplePromptQueue, room roomID: String, id: UUID, _ outcome: ApplePromptOutcome) {
        guard !roomID.isEmpty, queue.roomID(of: id) == roomID else { return }
        if disclosurePromptID == id { disclosurePromptID = nil }
        queue.resolve(id: id, outcome: outcome)
    }

    /// Call whenever this room's active prompt changes. The calm line shows
    /// only when the prompt that was on screen ended `.timedOut` in the
    /// queue (Sol R1 P2): an answer, Stop, a remote cancel or the background
    /// leaves no line, however late it came.
    func observe(_ queue: ApplePromptQueue, room roomID: String) {
        let active = queue.active(inRoom: roomID)
        if let shown, shown.id != active?.id {
            if queue.outcome(of: shown.id) == .timedOut {
                notice = .expired(confirm: shown.confirm)
            }
            if disclosurePromptID == shown.id { disclosurePromptID = nil }
            self.shown = nil
        }
        guard let active, shown?.id != active.id else { return }
        let confirm = if case .confirm = active { true } else { false }
        shown = (active.id, confirm)
    }

    /// The prompt whose sheet is on screen (set by the sheet's `onAppear`).
    @ObservationIgnored var sheetPromptID: UUID?

    /// The sheet left. A swipe down on this room's prompt that is still
    /// active answers `.dismissed`, whichever sheet it was (Sol R1 P1 #1):
    /// nothing is saved, sent or turned on, and the prompts queued behind it
    /// move up at once. A sheet closed because its prompt finished, or
    /// replaced by the next one, changes nothing.
    func sheetDismissed(_ queue: ApplePromptQueue, room roomID: String) {
        defer { sheetPromptID = nil }
        guard let id = sheetPromptID, queue.active(inRoom: roomID)?.id == id else { return }
        answer(queue, room: roomID, id: id, .dismissed)
    }

    /// The device echo of a committed save (`AppleAddedBanner`).
    func showAdded(_ kind: AppleAddedBanner.Kind) {
        notice = .added(kind)
    }

    /// Consumes a room-scoped committed save event at most once, showing
    /// `AppleAddedBanner` only in the assistant chat whose write committed.
    func observeCommittedSave(_ event: AppleCommittedSaveEvent?, room roomID: String) {
        guard let event else { clearNotice(); return }
        guard !roomID.isEmpty, event.roomID == roomID, event.id != lastHandledSaveID else { return }
        lastHandledSaveID = event.id
        showAdded(event.kind)
    }

    /// Consumes a room-scoped OS-denied prompt event at most once, showing the
    /// `card.denied` recovery card with "Open Settings" in that assistant chat.
    func observeDeniedPrompt(_ event: AppleDeniedSourceNotice?, room roomID: String) {
        guard let event else { clearDeniedSource(); return }
        guard !roomID.isEmpty, event.roomID == roomID, event.id != lastHandledDeniedID else { return }
        lastHandledDeniedID = event.id
        deniedSource = event.source
    }

    func clearDeniedSource() {
        deniedSource = nil
    }

    func clearNotice() {
        notice = nil
    }
}

extension AppleSourcesEngine {
    /// Allow on a Settings row's disclosure. Third-party AI consent is read
    /// live here and again by the service on its executor right before the
    /// OS dialog, as the in-chat path does: consent withdrawn in between
    /// never raises it (Sol R1 P1 #2). Nil when consent is already off.
    @discardableResult
    func turnOnFromSettings(_ source: AppleSource) async -> AppleSourceUIState? {
        aiConsentDidChange()
        guard aiConsentGranted() else { return nil }
        return await state.setSwitch(source, on: true, authorize: fence.settingsPermissionAuthorizer(for: source))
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
