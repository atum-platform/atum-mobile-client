import AtumChat
import Foundation
import Observation

// REQ-APPLE-INTEGRATIONS-01 Wave 3: the only prompt seam the chat UI (S4u,
// `ChatScreen.swift`) consumes (audit F4 §3.1). The to-device bridge awaits
// the person's answer here; the UI shows `active` and calls `resolve`.
//
// - FIFO, one active prompt at a time.
// - Each prompt has a 90 s deadline from the moment it is enqueued: the
//   platform's waiter moved to its 90 s prompt window when the bridge sent
//   `io.atum.device.progress`, so a prompt queued behind another never
//   outlives its waiter.
// - Stop (local tap or `io.atum.device.cancel`), the scene going to the
//   background and sign-out all end prompts with `.cancelled`; nothing is
//   saved after a cancelled confirm.
// - No display copy lives here. Previews and candidates carry values only;
//   S4u renders them with the locked Neon strings.

/// What the exact-preview confirm sheet shows: the operation, the OS default
/// destination's name and every value that will be saved, plus the OD-2
/// reason the sheet is shown.
struct AppleWritePreview: Equatable, Sendable {
    enum Operation: String, Equatable, Sendable {
        case createEvent
        case createReminder
        case completeReminder
    }

    var operation: Operation
    var destinationName: String
    var reason: AppleWriteDecision.Reason
    var title: String
    var start: Date?
    var end: Date?
    var allDay: Bool
    var due: AppleReminderDue?
    var repeatRule: AppleReminderRepeat?
    var location: String?
    var notes: String?

    init(operation: Operation, destinationName: String, reason: AppleWriteDecision.Reason, title: String,
         start: Date? = nil, end: Date? = nil, allDay: Bool = false, due: AppleReminderDue? = nil,
         repeatRule: AppleReminderRepeat? = nil, location: String? = nil, notes: String? = nil) {
        self.operation = operation
        self.destinationName = destinationName
        self.reason = reason
        self.title = title
        self.start = start
        self.end = end
        self.allDay = allDay
        self.due = due
        self.repeatRule = repeatRule
        self.location = location
        self.notes = notes
    }
}

/// One phone number or email address of a local contact. `label` is already
/// system-localized (`CNLabeledValue.localizedString(forLabel:)`).
struct AppleContactValue: Equatable, Hashable, Sendable, Identifiable {
    enum Kind: String, Equatable, Hashable, Sendable {
        case phone
        case email
    }

    var id: String
    var kind: Kind
    var label: String
    var value: String
}

/// A local contact offered in the picker. Never leaves the phone as a list:
/// only the one value the person picks is transmitted.
struct AppleContactCandidate: Equatable, Hashable, Sendable, Identifiable {
    var id: String
    var givenName: String
    var familyName: String
    var organization: String
    var phones: [AppleContactValue]
    var emails: [AppleContactValue]

    var values: [AppleContactValue] { phones + emails }
}

enum ApplePrompt: Equatable, Sendable, Identifiable {
    /// The contextual card (Allow / Not now). With `requiresAIConsentFirst`
    /// the UI shows the third-party AI consent prerequisite first.
    case consent(id: UUID, ownerEventID: String, source: AppleSource, requiresAIConsentFirst: Bool)
    /// The exact-preview confirm sheet (OD-2 / P0-3).
    case confirm(id: UUID, ownerEventID: String, preview: AppleWritePreview)
    /// The local picker for an ambiguous Contacts match (P1-5 / OD-4).
    case pickContact(id: UUID, ownerEventID: String, query: String, candidates: [AppleContactCandidate])

    var id: UUID {
        switch self {
        case let .consent(id, _, _, _), let .confirm(id, _, _), let .pickContact(id, _, _, _): id
        }
    }

    var ownerEventID: String {
        switch self {
        case let .consent(_, owner, _, _), let .confirm(_, owner, _), let .pickContact(_, owner, _, _): owner
        }
    }
}

enum ApplePromptOutcome: Equatable, Sendable {
    /// Consent card: Allow.
    case allowed
    /// Consent card: Not now (30-day suppression for that source).
    case notNow
    /// Confirm sheet: Save.
    case confirmed
    /// Picker: the one contact and the one value chosen.
    case picked(contactID: String, valueID: String)
    /// The person closed the prompt (Cancel, "None of these").
    case dismissed
    /// Stop, a remote cancel, the background or sign-out.
    case cancelled
    /// The 90 s deadline passed.
    case timedOut
}

@MainActor
@Observable
final class ApplePromptQueue {
    static let deadline = Duration.seconds(90)
    /// Owner events whose turn was stopped; bounded, cleared on sign-out.
    static let cancelledOwnerEventCapacity = 64

    /// The prompt on screen, if any.
    private(set) var active: ApplePrompt?
    /// Prompts waiting behind `active`, oldest first.
    private(set) var queued: [ApplePrompt] = []

    @ObservationIgnored private var waiters: [UUID: CheckedContinuation<ApplePromptOutcome, Never>] = [:]
    @ObservationIgnored private var timers: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var cancelledOwnerEvents: [String] = []
    /// The assistant room each waiting prompt belongs to (S4u Sol R1 P1 #3):
    /// only that room's chat shows or answers it.
    @ObservationIgnored private var rooms: [UUID: String] = [:]
    /// How the most recent prompts ended (bounded), so the chat says "timed
    /// out" only for a prompt that did (S4u Sol R1 P2).
    @ObservationIgnored private var outcomes: [(id: UUID, outcome: ApplePromptOutcome)] = []
    static let outcomeCapacity = 16
    @ObservationIgnored private let deadline: Duration
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void

    init(deadline: Duration = ApplePromptQueue.deadline,
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.deadline = deadline
        self.sleep = sleep
    }

    var hasPrompts: Bool { active != nil || !queued.isEmpty }

    /// Shows `prompt` (now, or after those ahead of it) and returns the
    /// person's answer, `.timedOut` after the deadline, or `.cancelled`.
    /// A prompt for a stopped turn, or a cancelled caller task, returns
    /// `.cancelled` at once. `roomID` is the assistant room of the request:
    /// only that chat shows the prompt (a prompt without one shows nowhere).
    func enqueue(_ prompt: ApplePrompt, roomID: String? = nil) async -> ApplePromptOutcome {
        guard !isOwnerEventCancelled(prompt.ownerEventID), waiters[prompt.id] == nil, !Task.isCancelled else {
            return .cancelled
        }
        let id = prompt.id
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<ApplePromptOutcome, Never>) in
                waiters[id] = continuation
                if let roomID { rooms[id] = roomID }
                if active == nil { active = prompt } else { queued.append(prompt) }
                timers[id] = Task { @MainActor [weak self, sleep, deadline] in
                    do { try await sleep(deadline) } catch { return }
                    self?.finish(id, .timedOut)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(id, .cancelled) }
        }
    }

    /// The active prompt when it belongs to `roomID`'s chat, else nil.
    func active(inRoom roomID: String) -> ApplePrompt? {
        guard let active, !roomID.isEmpty, rooms[active.id] == roomID else { return nil }
        return active
    }

    /// The room of a prompt still waiting, nil once it ended.
    func roomID(of id: UUID) -> String? {
        rooms[id]
    }

    /// How a recently ended prompt ended.
    func outcome(of id: UUID) -> ApplePromptOutcome? {
        outcomes.last { $0.id == id }?.outcome
    }

    /// The UI's answer for the prompt with this ID.
    func resolve(id: UUID, outcome: ApplePromptOutcome) {
        finish(id, outcome)
    }

    /// Updates an active contact picker's candidates in place (e.g., after the
    /// person grants access to more contacts via iOS 18+ `ContactAccessButton`).
    func updatePickCandidates(id: UUID, candidates: [AppleContactCandidate]) {
        guard case let .pickContact(activeID, ownerEventID, query, _)? = active, activeID == id else { return }
        active = .pickContact(id: activeID, ownerEventID: ownerEventID, query: query, candidates: candidates)
    }

    func cancel(id: UUID) {
        finish(id, .cancelled)
    }

    /// Stop on that owner turn: ends its prompts and refuses later ones.
    func cancelForOwnerEvent(_ ownerEventID: String) {
        guard !ownerEventID.isEmpty else { return }
        if !cancelledOwnerEvents.contains(ownerEventID) {
            cancelledOwnerEvents.append(ownerEventID)
            if cancelledOwnerEvents.count > Self.cancelledOwnerEventCapacity { cancelledOwnerEvents.removeFirst() }
        }
        for prompt in allPrompts where prompt.ownerEventID == ownerEventID { finish(prompt.id, .cancelled) }
    }

    func isOwnerEventCancelled(_ ownerEventID: String) -> Bool {
        cancelledOwnerEvents.contains(ownerEventID)
    }

    /// The scene went to the background (not `.inactive`: an OS permission
    /// dialog makes the scene inactive and must survive, audit F4-11).
    func cancelAllForBackground() {
        for prompt in allPrompts { finish(prompt.id, .cancelled) }
    }

    /// Sign-out or account deletion: end everything and forget stopped turns.
    func cancelAllForSignOut() {
        for prompt in allPrompts { finish(prompt.id, .cancelled) }
        cancelledOwnerEvents.removeAll()
    }

    private var allPrompts: [ApplePrompt] { (active.map { [$0] } ?? []) + queued }

    private func finish(_ id: UUID, _ outcome: ApplePromptOutcome) {
        guard let waiter = waiters.removeValue(forKey: id) else { return }
        timers.removeValue(forKey: id)?.cancel()
        rooms.removeValue(forKey: id)
        outcomes.append((id, outcome))
        if outcomes.count > Self.outcomeCapacity { outcomes.removeFirst() }
        if active?.id == id {
            active = queued.isEmpty ? nil : queued.removeFirst()
        } else {
            queued.removeAll { $0.id == id }
        }
        waiter.resume(returning: outcome)
    }
}
