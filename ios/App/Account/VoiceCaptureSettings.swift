import AtumChat
import CryptoKit
import Foundation
import Observation
import SwiftUI

// Settings › Voice capture (action-button-voice §3.5, §3.6; lane C3). The page
// draws one `VoiceCaptureSettingsState` and acts through
// `VoiceCaptureSettingsModel.Operations`, so the live app (I1) and the scripted
// host feed the same views. Nothing here records, uploads or reads lock state.

// MARK: - State

/// Everything the page and its Settings row show. Pure value; the live app
/// builds it from the capture controller, queue, delivery status and roster.
struct VoiceCaptureSettingsState: Equatable, Sendable {
    enum Microphone: Equatable, Sendable { case allowed, undetermined, denied }
    /// The Voice capture chat: registered, still to create, or the server
    /// route is off (`404` on `PUT …/captures/room`, §7).
    enum Room: Equatable, Sendable { case ready, needed, unavailable }

    /// One owned assistant and its registered spoken names (0–3, §2.5).
    struct Agent: Identifiable, Equatable, Sendable {
        let userID: String
        let name: String
        var aliases: [String]
        var id: String { userID }
    }

    /// A command decision the page can show in its In progress section (§2.7).
    struct Command: Identifiable, Equatable, Sendable {
        enum Phase: Equatable, Sendable { case queued, dispatched, cancelled, stopped, uncertain }
        let captureID: UUID
        let agentUserID: String
        let phase: Phase
        var id: UUID { captureID }
    }

    /// A `needs_confirmation` job (§3.6): the transcript as routed and its
    /// candidates, best first.
    struct Confirmation: Identifiable, Equatable, Sendable {
        let captureID: UUID
        let transcript: String
        let transcriptSha256: String
        let candidates: [String]
        var id: UUID { captureID }
    }

    /// A recording the phone keeps and can't send (§2.10, §4.3).
    struct HeldRecording: Identifiable, Equatable, Sendable {
        /// `tooLarge`, `roomChanged`, and `transcriptionConsentRequired` are
        /// delivery's persisted holds (`CaptureDelivery.Hold`, kept in the
        /// item's `lastError`): the recording is intact and never dropped.
        /// `unrecoverable` could not be saved as a whole recording.
        enum Reason: Equatable, Sendable { case tooLarge, roomChanged, unrecoverable, transcriptionConsentRequired }
        let id: UUID
        let reason: Reason
        let file: URL?
        var targetAssistantUserID: String? = nil
    }

    /// One recording's truthful status: where it went and when, whether it is
    /// still only on this iPhone, the homeserver's actual acknowledgement, and
    /// a processing result only when one was reported (never inferred from
    /// the event or upload).
    struct Recording: Identifiable, Equatable, Sendable {
        enum Delivery: Equatable, Sendable {
            /// Still being written or encoded on this iPhone.
            case saving
            /// Saved on this iPhone; no send attempted yet.
            case onPhone
            case sending
            /// A send failed and delivery will retry.
            case retrying
            /// A send went out but its acknowledgement was lost; delivery
            /// checks the room history before ever sending again.
            case checking
            /// The homeserver acknowledged the event at this time (nil for a
            /// recording delivered before acknowledgements were recorded).
            case delivered(at: Date?)
            case held(HeldRecording.Reason)
        }

        enum Processing: Equatable, Sendable {
            /// Direct assistant delivery reports no result to the phone.
            case notReported
            case inProgress, needsConfirmation, done, failed, stopped, cancelled
        }

        let id: UUID
        let recordedAt: Date
        let assistantUserID: String?
        let delivery: Delivery
        /// Nil until the homeserver acknowledged the event.
        let processing: Processing?
        let recovered: Bool
        var acknowledgedBeforeHold: Date? = nil
    }

    var signedIn = true
    var microphone = Microphone.undetermined
    var routingConsent = false
    var room = Room.needed
    var liveActivitiesEnabled = true
    var agents: [Agent] = []
    var commands: [Command] = []
    var confirmations: [Confirmation] = []
    /// Captures saved on this iPhone that intake has not accepted yet.
    var waiting = 0
    /// Captures recovered after Atum closed mid-recording.
    var recovered = 0
    var held: [HeldRecording] = []
    /// Every recording this account still has on record, newest first.
    var recordings: [Recording] = []

    /// What the page may show and do right now.
    enum Access: Equatable, Sendable {
        /// Delivery is attached for this account: setup, sending and
        /// recovery all work.
        case live
        /// Atum knows the account and read its recordings from this iPhone,
        /// but delivery is not attached yet (a cold start before the session
        /// is ready). The page lists the recordings and keeps Share and
        /// Delete; it never sends, records or asks for consent.
        case historyOnly
        /// Atum can't tell which account is signed in, or can't read the
        /// protected recordings on this iPhone yet. Nothing is listed.
        case locked
    }

    var access = Access.live

    /// Nothing can be shown: no current account, or its recordings are unreadable.
    static let locked = VoiceCaptureSettingsState(signedIn: false, access: .locked)

    /// Every step that gates intake is done.
    var isSetUp: Bool { signedIn && microphone == .allowed && routingConsent && room == .ready }

    /// The intro's example name: the owner's first owned assistant (§3.5 item 1).
    var exampleAgent: String? { agents.first?.name }

    func agentName(_ userID: String) -> String {
        if let agent = agents.first(where: { $0.userID == userID }) { return agent.name }
        // An agent this roster doesn't list yet: its localpart, never the full ID.
        let local = userID.drop { $0 == "@" }.prefix { $0 != ":" }
        return local.isEmpty ? userID : String(local)
    }

    /// The Settings row's subtitle (§3.5): Set up / {n} need your OK /
    /// action needed on held recordings / {n} waiting to send / On, plus
    /// Connecting before delivery attaches and Unavailable when locked.
    enum Summary: Equatable, Sendable {
        case setUp, confirm(Int), needsAction(Int), waiting(Int), on, connecting, unavailable
    }

    var summary: Summary {
        switch access {
        case .locked:
            return .unavailable
        case .historyOnly:
            if !held.isEmpty { return .needsAction(held.count) }
            if waiting > 0 { return .waiting(waiting) }
            return .connecting
        case .live:
            break
        }
        // A held recording waits on the owner even when setup has lapsed
        // (a transcription-consent hold is exactly that case).
        if signedIn, !held.isEmpty { return .needsAction(held.count) }
        guard isSetUp else { return .setUp }
        if !confirmations.isEmpty { return .confirm(confirmations.count) }
        if waiting > 0 { return .waiting(waiting) }
        return .on
    }

    /// The setup card's rows, in order (Hermes-native 3-step checklist).
    enum Step: String, CaseIterable, Sendable { case microphone, consent, button }
    /// ✓ done, ● the next thing to do, ○ later.
    enum Mark: Equatable, Sendable { case done, next, later }

    func isDone(_ step: Step) -> Bool {
        switch step {
        case .microphone: microphone == .allowed
        case .consent: routingConsent && room == .ready
        case .button: isSetUp
        }
    }

    func mark(_ step: Step) -> Mark {
        if isDone(step) { return .done }
        let next = Step.allCases.first { !isDone($0) }
        return next == step ? .next : .later
    }
}

extension VoiceCaptureSettingsState {
    /// Commands and confirmations from the persisted capture status
    /// (`CaptureDelivery.jobs()`), oldest first.
    static func project(jobs: [CaptureJob]) -> (commands: [Command], confirmations: [Confirmation]) {
        var commands: [Command] = []
        var confirmations: [Confirmation] = []
        for job in jobs.sorted(by: { $0.statusRevision < $1.statusRevision }) {
            guard let id = job.captureID else { continue }
            if job.state == .needsConfirmation, let transcript = job.transcript,
               let digest = job.transcriptSha256 {
                let candidates = job.candidateAgentUserIds ?? job.receipt?.agentUserId.map { [$0] } ?? []
                guard !candidates.isEmpty else { continue }
                confirmations.append(Confirmation(captureID: id, transcript: transcript,
                                                  transcriptSha256: digest, candidates: candidates))
            } else if let command = job.command, let phase = Command.Phase(command.state) {
                commands.append(Command(captureID: id, agentUserID: command.agentUserId, phase: phase))
            }
        }
        return (commands, confirmations)
    }

    /// Delivery's non-retryable hold tokens (`CaptureDelivery.Hold` raw
    /// values, persisted in `CaptureQueue.Item.lastError`).
    static let holdReasons: [String: HeldRecording.Reason] = [
        "mediaTooLarge": .tooLarge,
        "roomChanged": .roomChanged,
        "transcriptionConsentRequired": .transcriptionConsentRequired,
    ]

    /// Why the phone keeps `item` and won't send it; nil when it is sent,
    /// still sending, or still recording.
    static func heldReason(_ item: CaptureQueue.Item) -> HeldRecording.Reason? {
        if item.state == .unrecoverable { return .unrecoverable }
        guard [.queued, .uploading, .sent].contains(item.state), let token = item.lastError else { return nil }
        return holdReasons[token]
    }

    /// Waiting, recovered and held counts from the App Group queue. `file`
    /// is the staged recording a held row can share (I1 passes the queue's
    /// file for the item); without one the row offers only Delete.
    static func project(queue items: [CaptureQueue.Item],
                        file: (CaptureQueue.Item) -> URL? = { _ in nil })
        -> (waiting: Int, recovered: Int, held: [HeldRecording]) {
        var waiting = 0
        var held: [HeldRecording] = []
        for item in items {
            if let reason = heldReason(item) {
                held.append(HeldRecording(id: item.id, reason: reason, file: file(item),
                                          targetAssistantUserID: item.targetAssistantUserID))
            } else if item.state.isDeliveryState && item.state != .intakeAccepted {
                waiting += 1
            }
        }
        return (waiting, items.filter { $0.recoveredAt != nil && $0.state != .intakeAccepted }.count, held)
    }

    /// Per-recording status from the App Group queue (including recordings
    /// queued before this build or on another generation of the account),
    /// the account's acknowledgement evidence (which outlives the queue's
    /// media), the delivery journal's unconfirmed sends, and capture jobs
    /// where a route reports them. Newest first, one row per capture.
    static func projectRecordings(queue items: [CaptureQueue.Item],
                                  evidence: [CaptureDeliveryEvidence],
                                  unconfirmed: Set<UUID> = [],
                                  jobs: [CaptureJob] = [],
                                  primaryAssistantUserID: String? = nil,
                                  liveUploadingID: UUID? = nil) -> [Recording] {
        var acknowledged: [UUID: CaptureDeliveryEvidence] = [:]
        for record in evidence where acknowledged[record.captureID] == nil { acknowledged[record.captureID] = record }
        var latestJob: [UUID: CaptureJob] = [:]
        for job in jobs {
            guard let id = job.captureID else { continue }
            if (latestJob[id]?.statusRevision ?? 0) < job.statusRevision { latestJob[id] = job }
        }
        var rows: [UUID: Recording] = [:]
        for item in items where rows[item.id] == nil {
            let record = acknowledged[item.id]
            let delivery: Recording.Delivery
            if let reason = heldReason(item) {
                delivery = .held(reason)
            } else {
                switch item.state {
                case .recording, .encoding: delivery = .saving
                case .discarded, .unrecoverable: continue
                case .intakeAccepted: delivery = .delivered(at: record?.acknowledgedAt)
                case .queued, .uploading, .sent:
                    if let record { delivery = .delivered(at: record.acknowledgedAt) }
                    else if unconfirmed.contains(item.id) { delivery = .checking }
                    else if liveUploadingID == item.id { delivery = .sending }
                    else if item.attempts > 0 { delivery = .retrying }
                    else if item.state == .uploading { delivery = .sending }
                    else { delivery = .onPhone }
                }
            }
            rows[item.id] = Recording(
                id: item.id, recordedAt: item.recordedAt,
                assistantUserID: record.map { $0.assistantUserID } ?? (item.targetAssistantUserID ?? primaryAssistantUserID),
                delivery: delivery,
                processing: delivery.isDelivered ? processing(latestJob[item.id]) : nil,
                recovered: item.recoveredAt != nil,
                acknowledgedBeforeHold: item.isHeld ? record?.acknowledgedAt : nil
            )
        }
        // The queue drops a delivered recording after its retention; its evidence still tells.
        for record in acknowledged.values where rows[record.captureID] == nil {
            rows[record.captureID] = Recording(
                id: record.captureID, recordedAt: record.recordedAt, assistantUserID: record.assistantUserID,
                delivery: .delivered(at: record.acknowledgedAt), processing: processing(latestJob[record.captureID]),
                recovered: record.recovered
            )
        }
        return rows.values.sorted { ($0.recordedAt, $0.id.uuidString) > ($1.recordedAt, $1.id.uuidString) }
    }

    /// The page before delivery attaches (or without it): `owner`'s
    /// recordings read straight from this iPhone's capture store, including
    /// ones queued by an earlier build or another generation of the account,
    /// with the acknowledgements and reported results kept beside them.
    /// It only reads: no queue, journal, consent or cache is written, and no
    /// recording is sent. With no owner, no queue, or protected data that
    /// can't be read yet, it is `.locked` and lists nothing.
    @MainActor
    static func history(owner: CaptureQueue.Owner?, queue: CaptureQueue?, protectedDataAvailable: Bool,
                        agents: [Agent] = [], primaryAssistantUserID: String? = nil) -> VoiceCaptureSettingsState {
        guard let owner, let queue, protectedDataAvailable,
              let items = try? queue.items(accountUserID: owner.account.userID) else { return .locked }
        let local = project(queue: items, file: { item in
            guard item.state != .unrecoverable, let ogg = try? queue.files(id: item.id, owner: item.owner).ogg,
                  FileManager.default.fileExists(atPath: ogg.path) else { return nil }
            return ogg
        })
        let evidence = (try? CaptureDeliveryEvidenceStore(root: queue.root, userID: owner.account.userID)
            .records().sorted { $0.acknowledgedAt > $1.acknowledgedAt }) ?? []
        let jobs = (try? CaptureStatusStore(root: queue.root, owner: owner).records().map(\.job)) ?? []
        // Nothing is uploading while delivery is detached: an interrupted
        // send is still on this iPhone, and delivery checks the room before
        // it ever sends again.
        let recordings = projectRecordings(queue: items, evidence: evidence, jobs: jobs,
                                           primaryAssistantUserID: primaryAssistantUserID).map { row in
            guard case .sending = row.delivery else { return row }
            return Recording(id: row.id, recordedAt: row.recordedAt, assistantUserID: row.assistantUserID,
                             delivery: .onPhone, processing: row.processing, recovered: row.recovered)
        }
        return VoiceCaptureSettingsState(agents: agents, waiting: local.waiting, recovered: local.recovered,
                                         held: local.held, recordings: recordings, access: .historyOnly)
    }

    /// Only a reported job is a result; an event or upload never is.
    private static func processing(_ job: CaptureJob?) -> Recording.Processing {
        guard let job else { return .notReported }
        switch job.state {
        case .received, .transcribing, .routing, .delivering: return .inProgress
        case .needsConfirmation: return .needsConfirmation
        case .done: return .done
        case .failed: return .failed
        case .command:
            switch job.command?.state {
            case .queued?, .dispatched?: return .inProgress
            case .completed?, .replyPublished?: return .done
            case .stopped?: return .stopped
            case .cancelled?: return .cancelled
            case .failed?: return .failed
            case .uncertain?, nil: return .notReported
            }
        }
    }
}

extension VoiceCaptureSettingsState.Recording.Delivery {
    var isDelivered: Bool {
        if case .delivered = self { return true }
        return false
    }
}

extension VoiceCaptureSettingsState.Command.Phase {
    init?(_ state: CaptureJob.Command.State) {
        switch state {
        case .queued: self = .queued
        case .dispatched: self = .dispatched
        case .cancelled: self = .cancelled
        case .stopped: self = .stopped
        case .uncertain: self = .uncertain
        case .completed, .replyPublished, .failed: return nil
        }
    }

    /// Queued and dispatched commands are always listed; outcomes only for a
    /// Stop the owner pressed on this page.
    var isActive: Bool { self == .queued || self == .dispatched }
}

// MARK: - Routing consent

/// The owner's routing consent (§3.5 item 2: "stores `routingConsent = 1`; no
/// intake without it"), kept per account on this iPhone. Delivery (I1) reads
/// `version(for:)` and passes it as intake's `routingConsent`.
enum VoiceCaptureConsent {
    static let current = 1

    static func version(for userID: String, defaults: UserDefaults = .standard) -> Int {
        defaults.integer(forKey: key(userID))
    }

    static func grant(for userID: String, defaults: UserDefaults = .standard) {
        defaults.set(current, forKey: key(userID))
    }

    static func withdraw(for userID: String, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key(userID))
    }

    private static func key(_ userID: String) -> String {
        let digest = SHA256.hash(data: Data(userID.utf8)).map { String(format: "%02x", $0) }.joined()
        return "capture.routingConsent." + digest
    }
}

/// Local cache of per-assistant MSC4133 transcription consent granted on this
/// account so cold-launch voice capture can start immediately before Matrix
/// global account data syncs. It only decides whether setup looks finished:
/// every delivery still asks the server (`VoiceNoteTranscription.decide`), so
/// a cached mark can never authorize a send. REQ-CAPTURE-DELIVERY-01: each
/// mark records the provider it was observed for, and a `.required` or
/// `.unavailable` answer drops it, so a provider switch (e.g. to
/// `openrouter`) shows setup again instead of a stale "On".
enum VoiceCaptureTranscriptionConsentCache {
    static func isGranted(userID: String, assistantUserID: String,
                          defaults: UserDefaults = .standard) -> Bool {
        let saved = defaults.stringArray(forKey: key(userID)) ?? []
        return saved.contains(assistantUserID)
    }

    /// The provider the mark was last confirmed for; nil for no mark or a
    /// mark written before providers were recorded (re-checked once online).
    static func grantedProvider(userID: String, assistantUserID: String,
                                defaults: UserDefaults = .standard) -> VoiceNoteProvider? {
        guard isGranted(userID: userID, assistantUserID: assistantUserID, defaults: defaults),
              let raw = defaults.dictionary(forKey: providerKey(userID))?[assistantUserID] as? String else {
            return nil
        }
        return VoiceNoteProvider(rawValue: raw)
    }

    static func grant(userID: String, assistantUserID: String, provider: VoiceNoteProvider,
                      defaults: UserDefaults = .standard) {
        var saved = defaults.stringArray(forKey: key(userID)) ?? []
        if !saved.contains(assistantUserID) {
            saved.append(assistantUserID)
            defaults.set(saved, forKey: key(userID))
        }
        var providers = defaults.dictionary(forKey: providerKey(userID)) ?? [:]
        providers[assistantUserID] = provider.rawValue
        defaults.set(providers, forKey: providerKey(userID))
    }

    /// Drops the mark after the server answered `.required` or `.unavailable`.
    static func revoke(userID: String, assistantUserID: String, defaults: UserDefaults = .standard) {
        var saved = defaults.stringArray(forKey: key(userID)) ?? []
        if saved.contains(assistantUserID) {
            saved.removeAll { $0 == assistantUserID }
            defaults.set(saved, forKey: key(userID))
        }
        if var providers = defaults.dictionary(forKey: providerKey(userID)), providers[assistantUserID] != nil {
            providers[assistantUserID] = nil
            defaults.set(providers, forKey: providerKey(userID))
        }
    }

    /// Follows one server answer for `assistantUserID`.
    static func record(_ decision: VoiceNoteTranscription.Decision, userID: String, assistantUserID: String,
                       defaults: UserDefaults = .standard) {
        switch decision {
        case let .allowed(provider):
            grant(userID: userID, assistantUserID: assistantUserID, provider: provider, defaults: defaults)
        case .required, .unavailable:
            revoke(userID: userID, assistantUserID: assistantUserID, defaults: defaults)
        }
    }

    static func clear(for userID: String, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key(userID))
        defaults.removeObject(forKey: providerKey(userID))
    }

    private static func key(_ userID: String) -> String {
        "capture.transcriptionConsent." + digest(userID)
    }

    private static func providerKey(_ userID: String) -> String {
        "capture.transcriptionConsentProvider." + digest(userID)
    }

    private static func digest(_ userID: String) -> String {
        SHA256.hash(data: Data(userID.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Model

/// REQ-CAPTURE-DELIVERY-01: the transcription consent the owner is asked to
/// confirm ("Transcribe with OpenRouter?"), bound to the exact assistant whose
/// profile was checked and the provider it advertised then. A confirmation
/// grants only when both still match at that moment; a primary-assistant or
/// provider switch in between writes nothing and asks again.
struct CaptureTranscriptionConsentRequest: Hashable, Sendable {
    let assistantUserID: String
    let provider: VoiceNoteProvider
}

/// Where one consent step left things (`LiveAppModel.captureTranscriptionConsentStep`).
enum CaptureTranscriptionConsentStep: Equatable, Sendable {
    /// The account allows the assistant's current provider. `releasedHolds`
    /// is false when the tap had been shown for a different assistant.
    case allowed(releasedHolds: Bool)
    /// The owner must be asked (again) about exactly this request.
    case confirm(CaptureTranscriptionConsentRequest)
}

@MainActor @Observable
final class VoiceCaptureSettingsModel {
    /// What the page can do. The live app binds each to the capture lanes'
    /// APIs (`CaptureRoom.ensure`, `CaptureIntakeClient.cancel/decide/setAliases`,
    /// `CaptureDelivery`, `AVAudioApplication`); the scripted host binds fixtures.
    struct Operations {
        var refresh: @MainActor () async -> VoiceCaptureSettingsState
        var allowMicrophone: @MainActor () async -> Void
        /// Transcription consent for the primary assistant, in two steps
        /// (REQ-CAPTURE-DELIVERY-01). Called with nil it only checks: it
        /// returns nil when the account already allows the assistant's
        /// current provider, or the (assistant, provider) the owner must be
        /// shown ("Transcribe with OpenRouter?"), and writes nothing. Called
        /// with the request the owner confirmed, it grants exactly that
        /// provider for exactly that assistant; when the primary assistant or
        /// its provider has switched since, nothing is written or released and
        /// the new request comes back for another confirmation. Throws when
        /// no provider is available.
        var allowRouting: @MainActor (CaptureTranscriptionConsentRequest?) async throws
            -> CaptureTranscriptionConsentRequest?
        var createRoom: @MainActor () async throws -> Void
        var cancel: @MainActor (UUID) async throws -> CaptureIntakeClient.Cancellation
        var decide: @MainActor (UUID, CaptureIntakeClient.Decision) async throws -> Void
        var setAliases: @MainActor (String, [String]) async throws -> Void
        /// The owner's "Try now": awaits the one delivery pass that ran past
        /// its retry deadline for this tap and throws when that pass failed
        /// (an item or the pass itself), so the page says so.
        var retryNow: @MainActor () async throws -> Void
        /// As `allowRouting`, for the assistant a held recording was made for.
        var allowHeldTranscription: @MainActor (UUID, CaptureTranscriptionConsentRequest?) async throws
            -> CaptureTranscriptionConsentRequest? = { _, _ in nil }
        /// Checks a `roomChanged` hold against today's roster without sending.
        var checkHeldRecovery: @MainActor (UUID) async throws -> CaptureDelivery.HeldRecoveryCheck = { _ in
            .blocked(.notHeld)
        }
        /// Sends a `roomChanged` hold only to the destination the owner confirmed.
        var confirmHeldRecovery: @MainActor (CaptureDelivery.HeldRecoveryProposal) async throws
            -> CaptureDelivery.HeldRecoveryResult = { _ in .blocked(.notHeld) }
        var deleteHeld: @MainActor (UUID) async throws -> Void
        var openChat: @MainActor () -> Void
        var openSystemSettings: @MainActor () -> Void

        /// A page that can only read its state and delete a held recording
        /// the owner asks to delete: every setup, send and decision route
        /// refuses, so opening it never records, sends or grants consent.
        static func readOnly(refresh: @escaping @MainActor () async -> VoiceCaptureSettingsState,
                             deleteHeld: @escaping @MainActor (UUID) async throws -> Void = { _ in
                                 throw CancellationError()
                             },
                             openSystemSettings: @escaping @MainActor () -> Void = {}) -> Operations {
            Operations(
                refresh: refresh,
                allowMicrophone: {},
                allowRouting: { _ in throw CancellationError() },
                createRoom: { throw CancellationError() },
                cancel: { _ in throw CancellationError() },
                decide: { _, _ in throw CancellationError() },
                setAliases: { _, _ in throw CancellationError() },
                retryNow: {},
                allowHeldTranscription: { _, _ in throw CancellationError() },
                deleteHeld: deleteHeld,
                openChat: {},
                openSystemSettings: openSystemSettings
            )
        }
    }

    /// For a host that has no capture store to read (no signed-in owner):
    /// the page says so and lists nothing.
    static func unavailable() -> VoiceCaptureSettingsModel {
        VoiceCaptureSettingsModel(state: .locked, operations: .readOnly(refresh: { .locked }))
    }

    enum Busy: Hashable {
        case microphone, consent, room, retry
        case command(UUID), decision(UUID), aliases(String), held(UUID), heldConsent(UUID), heldRecovery(UUID)
    }

    /// What a `roomChanged` row shows after the owner checked it.
    enum HeldRecoveryPrompt: Equatable {
        /// The destination to confirm, visible before anything is sent.
        case confirm(CaptureDelivery.HeldRecoveryProposal)
        case blocked(CaptureDelivery.HeldRecoveryBlock)
    }

    enum AliasResult: Equatable { case saved, conflict, failed }

    private(set) var state: VoiceCaptureSettingsState
    private(set) var busy: Set<Busy> = []
    /// A Stop that answered `202 stop_requested`, until status shows its outcome.
    private(set) var stopping: Set<UUID> = []
    /// A Stop that answered `200 cancelled`: shown at once, held until the
    /// next status poll agrees (persisted status still says queued until then).
    private(set) var cancelled: Set<UUID> = []
    /// The last action that failed, for its inline error line.
    private(set) var failed: Busy?
    /// Bumped on every finished action, for VoiceOver announcements.
    private(set) var outcomeToken = 0
    /// Whether the page action behind the latest `outcomeToken` failed.
    private(set) var lastActionFailed = false
    /// Recovery prompts on `roomChanged` rows, until sent, dismissed, or no longer held.
    private(set) var heldRecovery: [UUID: HeldRecoveryPrompt] = [:]
    /// When a check or confirmation of a row last ended without sending: the
    /// row shows it, so every tap visibly lands even when the answer repeats.
    private(set) var heldRecoveryCheckedAt: [UUID: Date] = [:]
    /// The assistant and transcription provider setup asks the owner to
    /// confirm ("Transcribe with OpenRouter?"), until confirmed or dismissed.
    private(set) var routingDisclosure: CaptureTranscriptionConsentRequest?
    /// The same question on a held recording's row, by recording.
    private(set) var heldTranscription: [UUID: CaptureTranscriptionConsentRequest] = [:]
    @ObservationIgnored var now: @MainActor () -> Date = Date.init

    /// Captures whose Stop was pressed here: their outcome stays on the page.
    @ObservationIgnored private var stoppedHere: Set<UUID> = []
    /// Confirmations answered here, hidden before the next status poll lands.
    /// Observed: the page and the Settings row's summary both read it.
    private var decided: Set<UUID> = []
    @ObservationIgnored private let operations: Operations

    init(state: VoiceCaptureSettingsState, operations: Operations) {
        self.state = state
        self.operations = operations
    }

    /// The In progress rows: active commands, plus outcomes of a Stop pressed here.
    var commands: [VoiceCaptureSettingsState.Command] {
        state.commands.compactMap { command in
            if command.phase.isActive, cancelled.contains(command.captureID) {
                return .init(captureID: command.captureID, agentUserID: command.agentUserID, phase: .cancelled)
            }
            return command.phase.isActive || stoppedHere.contains(command.captureID) ? command : nil
        }
    }

    var confirmations: [VoiceCaptureSettingsState.Confirmation] {
        state.confirmations.filter { !decided.contains($0.captureID) }
    }

    /// The Settings row's subtitle, counting a confirmation answered here as
    /// gone before the next status poll agrees.
    var summary: VoiceCaptureSettingsState.Summary {
        var shown = state
        shown.confirmations = confirmations
        return shown.summary
    }

    func refresh() async {
        apply(await operations.refresh())
    }

    func apply(_ next: VoiceCaptureSettingsState) {
        state = next
        stopping = stopping.filter { id in next.commands.contains { $0.captureID == id && $0.phase.isActive } }
        cancelled = cancelled.filter { id in next.commands.contains { $0.captureID == id && $0.phase.isActive } }
        decided = decided.filter { id in next.confirmations.contains { $0.captureID == id } }
        heldRecovery = heldRecovery.filter { id, _ in
            next.held.contains { $0.id == id && $0.reason == .roomChanged }
        }
        heldRecoveryCheckedAt = heldRecoveryCheckedAt.filter { id, _ in
            next.held.contains { $0.id == id && $0.reason == .roomChanged }
        }
        heldTranscription = heldTranscription.filter { id, _ in next.held.contains { $0.id == id } }
        if next.routingConsent { routingDisclosure = nil }
    }

    func allowMicrophone() async {
        await run(.microphone) { await self.operations.allowMicrophone() }
    }

    /// Step 1 of transcription consent: checks without granting. When the
    /// owner must agree, `routingDisclosure` names the provider to confirm.
    func allowRouting() async {
        await run(.consent) {
            self.routingDisclosure = nil
            self.routingDisclosure = try await self.operations.allowRouting(nil)
        }
    }

    /// Step 2: grants only the assistant and provider the page is showing.
    /// A primary-assistant or provider switch since step 1 grants nothing and
    /// shows the new question for another confirmation.
    func confirmRouting(_ request: CaptureTranscriptionConsentRequest) async {
        guard routingDisclosure == request else { return }
        await run(.consent) {
            self.routingDisclosure = nil
            self.routingDisclosure = try await self.operations.allowRouting(request)
        }
    }

    func dismissRoutingDisclosure() {
        guard !busy.contains(.consent) else { return }
        routingDisclosure = nil
    }

    func createRoom() async {
        await run(.room) { try await self.operations.createRoom() }
    }

    func retryNow() async {
        await run(.retry) { try await self.operations.retryNow() }
    }

    /// The "Try now" row shows while recordings wait, and also while its last
    /// attempt's error stands: a pass-level failure (e.g. a queue read) can
    /// refresh to nothing waiting, and that failure must stay on the page
    /// until the next "Try now" (REQ-CAPTURE-DELIVERY-01).
    var showsRetry: Bool { state.waiting > 0 || failed == .retry }

    /// Step 1 for a held recording: checks its assistant without granting;
    /// the recording stays held, untouched, until the owner confirms.
    func allowHeldTranscription(_ id: UUID) async {
        await run(.heldConsent(id)) {
            self.heldTranscription[id] = nil
            self.heldTranscription[id] = try await self.operations.allowHeldTranscription(id, nil)
        }
    }

    /// Step 2 for a held recording: grants only the assistant and provider
    /// this row shows.
    func confirmHeldTranscription(_ id: UUID, request: CaptureTranscriptionConsentRequest) async {
        guard heldTranscription[id] == request else { return }
        await run(.heldConsent(id)) {
            self.heldTranscription[id] = nil
            self.heldTranscription[id] = try await self.operations.allowHeldTranscription(id, request)
        }
    }

    func dismissHeldTranscription(_ id: UUID) {
        guard !busy.contains(.heldConsent(id)) else { return }
        heldTranscription[id] = nil
    }

    func deleteHeld(_ id: UUID) async {
        // A running recovery check or send finishes before the recording can go.
        guard !busy.contains(.heldRecovery(id)) else { return }
        await run(.held(id)) {
            self.heldRecovery[id] = nil
            try await self.operations.deleteHeld(id)
        }
    }

    /// Checks a `roomChanged` hold. Nothing is sent: a destination comes
    /// back only for the owner to confirm.
    func checkHeldRecovery(_ id: UUID) async {
        guard state.access == .live else { return }
        guard !busy.contains(.held(id)) else { return }
        await run(.heldRecovery(id)) {
            self.heldRecovery[id] = nil
            switch try await self.operations.checkHeldRecovery(id) {
            case let .confirm(proposal):
                self.heldRecovery[id] = .confirm(proposal)
                self.heldRecoveryCheckedAt[id] = nil
            case let .blocked(block):
                self.heldRecovery[id] = .blocked(block)
                self.heldRecoveryCheckedAt[id] = self.now()
            case .delivered:
                self.heldRecoveryCheckedAt[id] = nil
            }
        }
    }

    /// Sends only the destination this row is showing; a fresh check that
    /// disagrees shows the new result for another confirmation.
    func confirmHeldRecovery(_ proposal: CaptureDelivery.HeldRecoveryProposal) async {
        guard state.access == .live else { return }
        let id = proposal.id
        guard !busy.contains(.held(id)), heldRecovery[id] == .confirm(proposal) else { return }
        await run(.heldRecovery(id)) {
            self.heldRecovery[id] = nil
            switch try await self.operations.confirmHeldRecovery(proposal) {
            case .queued, .delivered, .changed(.delivered):
                self.heldRecoveryCheckedAt[id] = nil
            case let .blocked(block), let .changed(.blocked(block)):
                self.heldRecovery[id] = .blocked(block)
                self.heldRecoveryCheckedAt[id] = self.now()
            case let .changed(.confirm(fresh)):
                self.heldRecovery[id] = .confirm(fresh)
                self.heldRecoveryCheckedAt[id] = nil
            }
        }
    }

    func dismissHeldRecovery(_ id: UUID) {
        guard !busy.contains(.heldRecovery(id)) else { return }
        heldRecovery[id] = nil
    }

    /// Stop on a queued command cancels it (`200 cancelled`); after dispatch
    /// it records a Stop on the running turn (`202 stop_requested`, §2.7).
    func stop(_ command: VoiceCaptureSettingsState.Command) async {
        let id = command.captureID
        stoppedHere.insert(id)
        await run(.command(id)) {
            switch try await self.operations.cancel(id) {
            case .cancelled:
                self.cancelled.insert(id)
            case .stopRequested:
                self.stopping.insert(id)
            }
        }
    }

    func decide(_ confirmation: VoiceCaptureSettingsState.Confirmation, send agentUserID: String?) async {
        let id = confirmation.captureID
        let decision = CaptureIntakeClient.Decision(action: agentUserID == nil ? .inbox : .send,
                                                    agentUserId: agentUserID,
                                                    transcriptSha256: confirmation.transcriptSha256)
        await run(.decision(id)) {
            try await self.operations.decide(id, decision)
            self.decided.insert(id)
        }
    }

    /// Saves an assistant's whole alias list; `409 capture_alias_conflict`
    /// keeps the old list and says so.
    func saveAliases(_ aliases: [String], for agentUserID: String) async -> AliasResult {
        let key = Busy.aliases(agentUserID)
        guard !busy.contains(key) else { return .failed }
        busy.insert(key)
        defer { busy.remove(key); outcomeToken &+= 1 }
        do {
            try await operations.setAliases(agentUserID, aliases)
            if let index = state.agents.firstIndex(where: { $0.userID == agentUserID }) {
                state.agents[index].aliases = aliases
            }
            return .saved
        } catch let failure as CaptureIntakeClient.Failure where failure.code == "capture_alias_conflict" {
            return .conflict
        } catch {
            return .failed
        }
    }

    func openChat() { operations.openChat() }
    func openSystemSettings() { operations.openSystemSettings() }

    /// Runs one action. Its control stays busy until the refreshed state has
    /// landed, so it never re-enables against the state from before the action.
    private func run(_ key: Busy, _ body: @escaping @MainActor () async throws -> Void) async {
        guard !busy.contains(key) else { return }
        busy.insert(key)
        defer {
            busy.remove(key)
            outcomeToken &+= 1
        }
        if failed == key { failed = nil }
        do {
            try await body()
            await refresh()
            lastActionFailed = false
        } catch {
            await refresh()
            if key == .room && state.room == .unavailable {
                if failed == .room { failed = nil }
                lastActionFailed = false
            } else {
                failed = key
                lastActionFailed = true
            }
        }
    }
}

// MARK: - Settings row

/// The Settings row after Notifications (§3.5), and on the Settings index
/// itself: "Voice capture" with On / Set up / {n} waiting to send / {n} need
/// your OK. Drawn like `AtumSettingsRow`, with the microphone glyph. It is
/// always drawn, so the recordings stay findable even before delivery attaches.
struct VoiceCaptureSettingsRow: View {
    let design: LiveDesign
    let summary: VoiceCaptureSettingsState.Summary
    var identifier = "account.settings.voiceCapture"
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme

    static func value(_ summary: VoiceCaptureSettingsState.Summary, copy: CaptureCopy) -> String {
        switch summary {
        case .setUp: copy.statusSetup
        case let .confirm(count): copy.statusConfirm(count)
        case let .needsAction(count): copy.statusNeedsAction(count)
        case let .waiting(count): copy.statusWaiting(count)
        case .on: copy.statusOn
        case .connecting: copy.statusConnecting
        case .unavailable: copy.statusUnavailable
        }
    }

    var body: some View {
        Button(action: action) {
            VoiceCaptureRowLabel(design: design, summary: summary, drawsChevron: true)
        }
        .buttonStyle(.plain)
        .listRowBackground(AtumVisualSystem(design: design).kitColor(.surface, scheme: scheme))
        .accessibilityIdentifier(identifier)
    }
}

struct VoiceCaptureRowLabel: View {
    let design: LiveDesign
    let summary: VoiceCaptureSettingsState.Summary
    let drawsChevron: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let atum = AtumVisualSystem(design: design)
        let copy = CaptureCopy(design: design)
        let value = VoiceCaptureSettingsRow.value(summary, copy: copy)
        HStack(spacing: design.kit.space(.s3)) {
            Image(design.symbol("Mic"))
                .font(.title3.weight(.light))
                .foregroundStyle(atum.color(.soft, scheme: scheme))
                .frame(width: 28)
                .accessibilityHidden(true)
            labels(atum, title: copy.title, value: value)
            if drawsChevron {
                Image(atum.symbol(.chevronRight))
                    .font(.footnote)
                    .foregroundStyle(atum.kitColor(.ink4, scheme: scheme))
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: 52)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(copy.title + ", " + value)
    }

    @ViewBuilder private func labels(_ atum: AtumVisualSystem, title: String, value: String) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: design.kit.space(.s1)))
            : AnyLayout(HStackLayout(spacing: design.kit.space(.s2)))
        layout {
            Text(title)
                .font(.body)
                .foregroundStyle(atum.color(.ink, scheme: scheme))
            if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: design.kit.space(.s2)) }
            Text(value)
                .font(.body)
                .foregroundStyle(atum.color(.muted, scheme: scheme))
        }
        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Page

struct VoiceCaptureSettingsPage: View {
    let design: LiveDesign
    let model: VoiceCaptureSettingsModel

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var editingAgent: VoiceCaptureSettingsState.Agent?

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }
    private var copy: CaptureCopy { CaptureCopy(design: design) }
    @State private var historyUnlocked = UIApplication.shared.isProtectedDataAvailable
    private var state: VoiceCaptureSettingsState { historyUnlocked ? model.state : .locked }

    var body: some View {
        List {
            header
            switch state.access {
            case .locked:
                EmptyView()
            case .historyOnly:
                // Before delivery attaches: the recordings and their
                // recovery controls only. Setup, Try now and the chat link
                // return once delivery is attached.
                if state.recordings.isEmpty { emptyHistory } else { recordings }
                historyStatus
            case .live where state.signedIn:
                setup
                if !state.liveActivitiesEnabled { liveActivities }
                if !model.commands.isEmpty { inProgress }
                if !model.confirmations.isEmpty { confirmations }
                if !state.recordings.isEmpty { recordings }
                status
            case .live:
                EmptyView()
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(atum.color(.ground, scheme: scheme).ignoresSafeArea())
        .phoneScreenName(copy.title)
        .accessibilityIdentifier("capture.settings")
        .task { await model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
            historyUnlocked = false
            editingAgent = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
            Task {
                await model.refresh()
                historyUnlocked = UIApplication.shared.isProtectedDataAvailable
            }
        }
        .onChange(of: model.outcomeToken) { _, _ in
            // The spoken-names sheet shows its own result in place.
            if editingAgent == nil { announceOutcome() }
        }
        .onChange(of: scenePhase) { _, phase in
            // Back from iOS Settings (microphone, Live Activities).
            if phase == .active { Task { await model.refresh() } }
        }
        .atumSheet(item: $editingAgent) { agent in
            VoiceCaptureAliasesSheet(design: design, model: model, agent: agent)
        }
    }

    /// VoiceOver hears how a finished action went: the error line when it
    /// failed, otherwise the page's new summary.
    private func announceOutcome() {
        let message = model.lastActionFailed
            ? copy.errorGeneric
            : VoiceCaptureSettingsRow.value(model.summary, copy: copy)
        AccessibilityNotification.Announcement(message).post()
    }

    // MARK: Header (§3.5 item 1)

    private var header: some View {
        Section {
            VStack(spacing: kit.space(.s3)) {
                VoiceCaptureMicBadge(design: design, size: .header)
                Text(copy.title)
                    .font(kit.font(.title))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Text(headerText)
                    .font(kit.font(.callout))
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(headerIdentifier)
                if state.access == .historyOnly {
                    Text(copy.recordingsConnecting)
                        .font(.footnote)
                        .foregroundStyle(atum.color(.muted, scheme: scheme))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("capture.history.connecting")
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, kit.space(.s4))
            .listRowBackground(Color.clear)
        }
    }

    private var headerText: String {
        switch state.access {
        case .locked: copy.recordingsLocked
        case .historyOnly, .live: state.signedIn ? copy.hermesIntro(agent: state.exampleAgent) : copy.signedOut
        }
    }

    private var headerIdentifier: String {
        switch state.access {
        case .locked: "capture.history.locked"
        case .historyOnly, .live: state.signedIn ? "capture.settings.intro" : "capture.signedOut"
        }
    }

    // MARK: History before delivery attaches

    private var emptyHistory: some View {
        Section {
            Text(copy.recordingsEmpty)
                .font(.subheadline)
                .foregroundStyle(atum.color(.soft, scheme: scheme))
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 44, alignment: .leading)
                .accessibilityIdentifier("capture.history.empty")
        } header: {
            Text(copy.recordingsTitle)
                .accessibilityIdentifier("capture.recordings.header")
        }
    }

    /// The waiting and recovered counts, and held recordings the Recordings
    /// list does not show. No Try now: nothing sends until delivery attaches.
    @ViewBuilder private var historyStatus: some View {
        let unlisted = state.held.filter { held in !state.recordings.contains { $0.id == held.id } }
        if state.waiting > 0 || state.recovered > 0 || !unlisted.isEmpty {
            Section {
                if state.waiting > 0 {
                    Text(copy.statusWaiting(state.waiting))
                        .font(.body)
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 44, alignment: .leading)
                        .accessibilityIdentifier("capture.status.waiting")
                }
                if state.recovered > 0 {
                    Text(copy.recovered(state.recovered))
                        .font(.subheadline)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 44, alignment: .leading)
                        .accessibilityIdentifier("capture.status.recovered")
                }
                ForEach(unlisted) { recording in
                    heldRow(recording)
                }
            }
        }
    }

    // MARK: Setup (§3.5 item 2)

    private var setup: some View {
        Section {
            ForEach(VoiceCaptureSettingsState.Step.allCases, id: \.self) { step in
                stepRow(step)
            }
        }
    }

    @ViewBuilder private func stepRow(_ step: VoiceCaptureSettingsState.Step) -> some View {
        let mark = state.mark(step)
        VStack(alignment: .leading, spacing: kit.space(.s2)) {
            HStack(alignment: .firstTextBaseline, spacing: kit.space(.s3)) {
                markGlyph(mark)
                VStack(alignment: .leading, spacing: kit.space(.s1)) {
                    // The title is the step's heading and carries its done
                    // state; each body line is its own element, so VoiceOver
                    // reads title, then guidance, then the action in order.
                    Text(stepTitle(step))
                        .font(.body)
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityValue(mark == .done ? copy.statusOn : "")
                        .accessibilityIdentifier("capture.setup." + step.rawValue + ".title")
                    ForEach(stepBody(step), id: \.self) { line in
                        Text(line)
                            .font(.footnote)
                            .foregroundStyle(atum.color(.soft, scheme: scheme))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("capture.setup." + step.rawValue + ".body")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            stepAction(step, mark: mark)
                .padding(.leading, Self.glyphColumn + kit.space(.s3))
        }
        .padding(.vertical, kit.space(.s2))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("capture.setup." + step.rawValue)
    }

    private static let glyphColumn: CGFloat = 28

    private func markGlyph(_ mark: VoiceCaptureSettingsState.Mark) -> some View {
        let glyph: AtumGlyph
        let color: Color
        switch mark {
        case .done: glyph = .checkCircle; color = atum.kitColor(.ok, scheme: scheme)
        case .next: glyph = .circle; color = atum.kitColor(.ink, scheme: scheme)
        case .later: glyph = .circle; color = atum.kitColor(.ink4, scheme: scheme)
        }
        return ZStack {
            Image(atum.symbol(glyph))
                .font(.body.weight(mark == .done ? .semibold : .regular))
                .foregroundStyle(color)
            if mark == .next {
                Circle().fill(color).frame(width: kit.space(.s2), height: kit.space(.s2))
            }
        }
        .frame(width: Self.glyphColumn)
        .accessibilityHidden(true)
    }

    private func stepTitle(_ step: VoiceCaptureSettingsState.Step) -> String {
        switch step {
        case .microphone: copy.micTitle
        case .consent: copy.overlaySetupTranscriptionTitle
        case .button: copy.buttonTitle
        }
    }

    private func stepBody(_ step: VoiceCaptureSettingsState.Step) -> [String] {
        switch step {
        case .microphone: state.microphone == .denied ? [copy.micDenied] : []
        case .consent:
            state.room == .unavailable
                ? [copy.overlaySetupNoCloudAssistant]
                : [copy.overlaySetupTranscriptionBody]
        case .button: [copy.buttonBody, copy.buttonOther]
        }
    }

    @ViewBuilder private func stepAction(_ step: VoiceCaptureSettingsState.Step,
                                         mark: VoiceCaptureSettingsState.Mark) -> some View {
        let kind: AtumKitButtonStyle.Kind = mark == .next ? .primary : .secondary
        switch step {
        case .microphone where state.microphone == .undetermined:
            actionButton(copy.micAllow, kind: kind, busy: .microphone, id: "capture.setup.microphone.allow") {
                await model.allowMicrophone()
            }
        case .microphone where state.microphone == .denied:
            actionButton(copy.openSettings, kind: kind, busy: nil, id: "capture.setup.microphone.openSettings") {
                model.openSystemSettings()
            }
        case .consent where !state.routingConsent && state.room != .unavailable:
            if let request = model.routingDisclosure {
                transcriptionDisclosure(request.provider, busy: .consent, id: "capture.setup.consent.disclosure",
                                        confirm: { await model.confirmRouting(request) },
                                        cancel: { model.dismissRoutingDisclosure() })
            } else {
                actionButton(copy.consentAllow, kind: kind, busy: .consent, id: "capture.setup.consent.allow") {
                    await model.allowRouting()
                }
            }
        default:
            EmptyView()
        }
    }

    // MARK: Live Activities (§3.5 item 3)

    private var liveActivities: some View {
        Section {
            VStack(alignment: .leading, spacing: kit.space(.s3)) {
                HStack(alignment: .firstTextBaseline, spacing: kit.space(.s3)) {
                    Image(atum.symbol(.alertCircle))
                        .font(.body)
                        .foregroundStyle(atum.kitColor(.warn, scheme: scheme))
                        .frame(width: Self.glyphColumn)
                        .accessibilityHidden(true)
                    Text(copy.liveActivitiesOff)
                        .font(.body)
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("capture.liveActivities.off")
                }
                actionButton(copy.openSettings, kind: .secondary, busy: nil,
                             id: "capture.liveActivities.openSettings") {
                    model.openSystemSettings()
                }
                .padding(.leading, Self.glyphColumn + kit.space(.s3))
            }
            .padding(.vertical, kit.space(.s2))
        }
    }

    // MARK: In progress (§3.5 item 4)

    private var inProgress: some View {
        Section {
            ForEach(model.commands) { command in
                commandRow(command)
            }
        }
    }

    @ViewBuilder private func commandRow(_ command: VoiceCaptureSettingsState.Command) -> some View {
        let agent = state.agentName(command.agentUserID)
        let stopping = model.stopping.contains(command.captureID)
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: kit.space(.s2)))
            : AnyLayout(HStackLayout(spacing: kit.space(.s3)))
        layout {
            HStack(alignment: .firstTextBaseline, spacing: kit.space(.s3)) {
                Image(design.symbol("Mic"))
                    .font(.body)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .frame(width: Self.glyphColumn)
                    .accessibilityHidden(true)
                Text(commandText(command, agent: agent))
                    .font(.body)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("capture.command.text")
            }
            if command.phase.isActive {
                if stopping {
                    ProgressView()
                        .frame(minWidth: 44, minHeight: 44)
                        .padding(.leading, dynamicTypeSize.isAccessibilitySize ? Self.glyphColumn + kit.space(.s3) : 0)
                } else {
                    actionButton(command.phase == .queued ? copy.statusStop : copy.statusStopAgent(agent),
                                 kind: .secondary, busy: .command(command.captureID), id: "capture.command.stop") {
                        await model.stop(command)
                    }
                    .padding(.leading, dynamicTypeSize.isAccessibilitySize ? Self.glyphColumn + kit.space(.s3) : 0)
                }
            }
        }
        .padding(.vertical, kit.space(.s1))
        .frame(minHeight: 52)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("capture.command")
        if model.failed == .command(command.captureID) { errorLine }
    }

    private func commandText(_ command: VoiceCaptureSettingsState.Command, agent: String) -> String {
        switch command.phase {
        case .queued: copy.statusQueued(agent)
        case .dispatched: copy.statusSent(agent)
        case .cancelled: copy.noticeCancelled
        case .stopped: copy.receiptStopped(agent)
        case .uncertain: copy.receiptUncertain(agent)
        }
    }

    // MARK: Needs your OK (§3.6)

    private var confirmations: some View {
        Section {
            ForEach(model.confirmations) { confirmation in
                VoiceCaptureConfirmationCard(design: design, model: model, confirmation: confirmation)
            }
        } header: {
            Text(copy.confirmBanner(model.confirmations.count))
                .accessibilityIdentifier("capture.confirm.header")
        }
    }

    // MARK: How it's routed (§3.5 item 6)

    private var rules: some View {
        Section {
            ruleRow(copy.rulesAgent(agent: state.exampleAgent), glyph: .users)
            ruleRow(copy.rulesDrive, glyph: .folder)
            ruleRow(copy.rulesInbox, glyph: .fileText)
        } footer: {
            footer(copy.rulesQueued)
                .accessibilityIdentifier("capture.rules.queued")
        }
    }

    private func ruleRow(_ text: String, glyph: AtumGlyph) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: kit.space(.s3)) {
            Image(atum.symbol(glyph))
                .font(.body)
                .foregroundStyle(atum.color(.muted, scheme: scheme))
                .frame(width: Self.glyphColumn)
                .accessibilityHidden(true)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, kit.space(.s1))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("capture.rules.row")
    }

    // MARK: Spoken names (§3.5 item 7)

    private var spokenNames: some View {
        Section {
            ForEach(state.agents) { agent in
                Button { editingAgent = agent } label: {
                    HStack(spacing: kit.space(.s3)) {
                        Image(atum.symbol(.user))
                            .font(.body)
                            .foregroundStyle(atum.color(.soft, scheme: scheme))
                            .frame(width: Self.glyphColumn)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: kit.space(.s1)) {
                            Text(agent.name)
                                .font(.body)
                                .foregroundStyle(atum.color(.ink, scheme: scheme))
                            if !agent.aliases.isEmpty {
                                Text(agent.aliases.joined(separator: ", "))
                                    .font(.subheadline)
                                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                            }
                        }
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Image(atum.symbol(.chevronRight))
                            .font(.footnote)
                            .foregroundStyle(atum.kitColor(.ink4, scheme: scheme))
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("capture.aliases.agent")
            }
        } header: {
            Text(copy.aliasesTitle)
        } footer: {
            footer(copy.aliasesFooter)
        }
    }

    // MARK: Status and privacy (§3.5 items 8–9)

    private var status: some View {
        Section {
            // The retry error renders with the button, not with the count:
            // a failed "Try now" stays visible when nothing is listed waiting.
            if model.showsRetry {
                HStack(spacing: kit.space(.s3)) {
                    if state.waiting > 0 {
                        Text(copy.statusWaiting(state.waiting))
                            .font(.body)
                            .foregroundStyle(atum.color(.ink, scheme: scheme))
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("capture.status.waiting")
                    }
                    actionButton(copy.tryNow, kind: .secondary, busy: .retry, id: "capture.status.tryNow") {
                        await model.retryNow()
                    }
                    if state.waiting == 0 { Spacer(minLength: 0) }
                }
                .frame(minHeight: 52)
            }
            if state.recovered > 0 {
                Text(copy.recovered(state.recovered))
                    .font(.subheadline)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 44, alignment: .leading)
                    .accessibilityIdentifier("capture.status.recovered")
            }
            // Held recordings not listed under Recordings keep their own row.
            ForEach(state.held.filter { held in !state.recordings.contains { $0.id == held.id } }) { recording in
                heldRow(recording)
            }
            if state.room == .ready {
                let openTitle = state.exampleAgent.map { copy.hermesOpenChat($0) } ?? copy.openChat
                actionButton(openTitle, kind: .plain, busy: nil, id: "capture.status.openChat") {
                    model.openChat()
                }
            }
        } footer: {
            privacyFooter
        }
    }

    // MARK: Recordings (per-recording delivery status)

    private var recordings: some View {
        Section {
            ForEach(state.recordings) { recording in
                recordingRow(recording)
            }
        } header: {
            Text(copy.recordingsTitle)
                .accessibilityIdentifier("capture.recordings.header")
        }
    }

    @ViewBuilder private func recordingRow(_ recording: VoiceCaptureSettingsState.Recording) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: kit.space(.s3)) {
            recordingStatusView(recording.delivery)
                .frame(width: kit.space(.s5))
                .accessibilityHidden(true)
            recordingDetails(recording)
        }
        .padding(.vertical, kit.space(.s2))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("capture.recording")
    }

    /// The row's leading status at a glance (REQ-VOICE-CAPTURE-VISUAL-STATUS-UX-01):
    /// a live spinner while the phone is working on it, a clock while it
    /// waits, a green check once delivered, an amber (or red when it can't be
    /// recovered) alert when it is held.
    @ViewBuilder private func recordingStatusView(_ delivery: VoiceCaptureSettingsState.Recording.Delivery) -> some View {
        switch Self.recordingStatusIcon(delivery, live: state.access == .live, reduceMotion: reduceMotion) {
        case .spinner:
            ProgressView()
                .controlSize(.small)
        case let .clock(active):
            Image(atum.symbol(.clock))
                .foregroundStyle(active ? atum.color(.ink, scheme: scheme) : atum.color(.soft, scheme: scheme))
        case .delivered:
            Image(atum.symbol(.checkCircle))
                .foregroundStyle(kit.color(.ok, scheme: scheme))
        case let .held(unrecoverable):
            Image(atum.symbol(.alertCircle))
                .foregroundStyle(unrecoverable ? kit.color(.danger, scheme: scheme) : kit.color(.warn, scheme: scheme))
        }
    }

    enum RecordingStatusIcon: Equatable {
        case spinner
        /// `active`: the phone is working on it but can't animate (history
        /// only, or Reduce Motion); otherwise it simply waits.
        case clock(active: Bool)
        case delivered
        case held(unrecoverable: Bool)
    }

    static func recordingStatusIcon(_ delivery: VoiceCaptureSettingsState.Recording.Delivery, live: Bool,
                                    reduceMotion: Bool) -> RecordingStatusIcon {
        switch delivery {
        case .saving, .sending, .checking, .retrying:
            live && !reduceMotion ? .spinner : .clock(active: true)
        case .onPhone: .clock(active: false)
        case .delivered: .delivered
        case let .held(reason): .held(unrecoverable: reason == .unrecoverable)
        }
    }

    @ViewBuilder private func recordingDetails(_ recording: VoiceCaptureSettingsState.Recording) -> some View {
        let agent = recording.assistantUserID.map { state.agentName($0) }
        VStack(alignment: .leading, spacing: kit.space(.s1)) {
            Text([Self.timestamp(recording.recordedAt, locale: design.locale), agent ?? copy.title].compactMap { $0 }
                .joined(separator: " · "))
                .font(.footnote)
                .foregroundStyle(atum.color(.muted, scheme: scheme))
                .accessibilityIdentifier("capture.recording.when")
            Text(deliveryText(recording.delivery, agent: agent))
                .font(.body)
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("capture.recording.delivery")
            if let acknowledged = recording.acknowledgedBeforeHold {
                Text(deliveryText(.delivered(at: acknowledged), agent: agent))
                    .font(.footnote)
                    .accessibilityIdentifier("capture.recording.ack")
            }
            if let processing = recording.processing, let line = processingText(processing, agent: agent) {
                Text(line)
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("capture.recording.processing")
            }
            if case .held = recording.delivery, let held = state.held.first(where: { $0.id == recording.id }) {
                heldRecoveryNote(held)
                heldTranscriptionNote(held)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: kit.space(.s2)) { heldActions(held) }
                    VStack(alignment: .leading, spacing: kit.space(.s2)) { heldActions(held) }
                }
                .padding(.top, kit.space(.s1))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Hours, minutes and seconds, so two taps a few seconds apart differ.
    static func clockTime(_ date: Date, locale: String) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .standard).locale(Locale(identifier: locale)))
    }

    static func timestamp(_ date: Date, locale: String) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(Locale(identifier: locale)))
    }

    private func deliveryText(_ delivery: VoiceCaptureSettingsState.Recording.Delivery, agent: String?) -> String {
        switch delivery {
        case .saving: copy.recordingSaving
        case .onPhone: copy.recordingOnPhone
        case .sending: copy.recordingSending
        case .retrying: copy.recordingRetrying
        case .checking: copy.recordingChecking
        case let .delivered(at):
            [copy.recordingDelivered(agent), at.map { Self.timestamp($0, locale: design.locale) }]
                .compactMap { $0 }.joined(separator: " · ")
        case let .held(reason): heldText(reason)
        }
    }

    /// Nil when there is nothing to say: an unreported result is not news
    /// (the delivery line already says where it went).
    private func processingText(_ processing: VoiceCaptureSettingsState.Recording.Processing,
                                agent: String?) -> String? {
        switch processing {
        case .notReported: nil
        case .inProgress: copy.recordingProcessing
        case .needsConfirmation: copy.recordingNeedsConfirmation
        case .done: copy.recordingProcessed
        case .failed: copy.recordingProcessingFailed
        case .stopped: copy.receiptStopped(agent ?? copy.title)
        case .cancelled: copy.noticeCancelled
        }
    }

    @ViewBuilder private func heldRow(_ recording: VoiceCaptureSettingsState.HeldRecording) -> some View {
        VStack(alignment: .leading, spacing: kit.space(.s2)) {
            Text(heldText(recording.reason))
                .font(.body)
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("capture.held.reason")
            heldRecoveryNote(recording)
            heldTranscriptionNote(recording)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: kit.space(.s2)) { heldActions(recording) }
                VStack(alignment: .leading, spacing: kit.space(.s2)) { heldActions(recording) }
            }
        }
        .padding(.vertical, kit.space(.s2))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("capture.held")
    }

    private func heldText(_ reason: VoiceCaptureSettingsState.HeldRecording.Reason) -> String {
        switch reason {
        case .tooLarge: copy.tooLarge
        case .roomChanged: copy.receiptFailed
        case .unrecoverable: copy.failed
        case .transcriptionConsentRequired: copy.hermesHeldConsent
        }
    }

    /// The destination a `roomChanged` row asks the owner to confirm, or why it can't be sent.
    @ViewBuilder private func heldRecoveryNote(_ recording: VoiceCaptureSettingsState.HeldRecording) -> some View {
        if state.access == .live, recording.reason == .roomChanged, let prompt = model.heldRecovery[recording.id] {
            VStack(alignment: .leading, spacing: kit.space(.s1)) {
                switch prompt {
                case let .confirm(proposal):
                    let agent = recoveryAgentName(proposal)
                    Text(copy.recoveryDestination(agent))
                        .font(kit.font(.bodyStrong))
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("capture.held.recovery.destination")
                    Text(verbatim: proposal.destination.roomID)
                        .font(.footnote)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("capture.held.recovery.room")
                    if proposal.roomChanged {
                        Text(copy.recoveryRoomChanged(agent))
                            .font(.footnote)
                            .foregroundStyle(atum.color(.soft, scheme: scheme))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("capture.held.recovery.roomChanged")
                    }
                case let .blocked(block):
                    Text(recoveryBlockedText(block))
                        .font(.footnote)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("capture.held.recovery.blocked")
                    if let checkedAt = model.heldRecoveryCheckedAt[recording.id] {
                        Text(copy.recoveryLastChecked(Self.clockTime(checkedAt, locale: design.locale)))
                            .font(.footnote)
                            .foregroundStyle(atum.color(.soft, scheme: scheme))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("capture.held.recovery.checkedAt")
                    }
                }
            }
            .padding(.top, kit.space(.s1))
        }
    }

    private func recoveryAgentName(_ proposal: CaptureDelivery.HeldRecoveryProposal) -> String {
        proposal.destination.name.isEmpty
            ? state.agentName(proposal.destination.assistantUserID)
            : proposal.destination.name
    }

    private func recoveryBlockedText(_ block: CaptureDelivery.HeldRecoveryBlock) -> String {
        switch block {
        case .checking, .notHeld: copy.recoveryChecking
        case .assistantUnavailable: copy.recoveryAssistantUnavailable
        case .ambiguous: copy.recoveryAmbiguous
        case .aiConsentRequired: copy.recoveryAIConsent
        case .transcriptionConsentRequired: copy.hermesHeldConsent
        }
    }

    /// The provider a held recording's transcription would use, named before
    /// anything is granted (REQ-CAPTURE-DELIVERY-01): "Transcribe with OpenRouter?".
    @ViewBuilder private func heldTranscriptionNote(_ recording: VoiceCaptureSettingsState.HeldRecording) -> some View {
        if state.access == .live, let request = model.heldTranscription[recording.id] {
            Text(design.transcribeWith(request.provider))
                .font(kit.font(.bodyStrong))
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, kit.space(.s1))
                .accessibilityIdentifier("capture.held.transcription.disclosure")
        }
    }

    @ViewBuilder private func heldActions(_ recording: VoiceCaptureSettingsState.HeldRecording) -> some View {
        let recovering = model.busy.contains(.heldRecovery(recording.id))
        let prompt = model.heldRecovery[recording.id]
        if state.access == .live, recording.reason == .transcriptionConsentRequired
            || (recording.reason == .roomChanged && prompt == .blocked(.transcriptionConsentRequired)) {
            if let request = model.heldTranscription[recording.id] {
                actionButton(design.text(.ok), kind: .primary, busy: .heldConsent(recording.id),
                             id: "capture.held.transcription.confirm") {
                    await model.confirmHeldTranscription(recording.id, request: request)
                }
                actionButton(design.text(.notNow), kind: .secondary, busy: nil,
                             id: "capture.held.transcription.cancel",
                             disabled: model.busy.contains(.heldConsent(recording.id))) {
                    model.dismissHeldTranscription(recording.id)
                }
            } else {
                actionButton(copy.hermesAllowTranscription, kind: .primary,
                             busy: .heldConsent(recording.id), id: "capture.held.allowTranscription") {
                    await model.allowHeldTranscription(recording.id)
                }
            }
        }
        if state.access == .live, recording.reason == .roomChanged {
            if case let .confirm(proposal) = prompt {
                actionButton(copy.confirmSend(recoveryAgentName(proposal)), kind: .primary,
                             busy: .heldRecovery(recording.id), id: "capture.held.recovery.confirm") {
                    await model.confirmHeldRecovery(proposal)
                }
                actionButton(copy.recoveryNotNow, kind: .secondary, busy: nil,
                             id: "capture.held.recovery.cancel", disabled: recovering) {
                    model.dismissHeldRecovery(recording.id)
                }
            } else {
                actionButton(copy.recoveryCheck, kind: prompt == nil ? .primary : .secondary,
                             busy: .heldRecovery(recording.id), id: "capture.held.recovery.check") {
                    await model.checkHeldRecovery(recording.id)
                }
            }
        }
        if let file = recording.file {
            ShareLink(item: file) {
                Text(copy.shareRecording)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                    .multilineTextAlignment(.leading)
            }
            .buttonStyle(AtumKitButtonStyle(kind: .secondary, height: .regular))
            .accessibilityIdentifier("capture.held.share")
        }
        actionButton(copy.delete, kind: .danger, busy: .held(recording.id), id: "capture.held.delete",
                     disabled: recovering) {
            await model.deleteHeld(recording.id)
        }
    }

    // MARK: Pieces

    /// The composer's consent question, as desktop words it
    /// (`copies.transcribeWith`, `copies.ok`, `copies.notNow`): the exact
    /// provider is named before the owner grants anything.
    private func transcriptionDisclosure(_ provider: VoiceNoteProvider, busy key: VoiceCaptureSettingsModel.Busy,
                                         id: String, confirm: @escaping @MainActor () async -> Void,
                                         cancel: @escaping @MainActor () -> Void) -> some View {
        VStack(alignment: .leading, spacing: kit.space(.s2)) {
            Text(design.transcribeWith(provider))
                .font(kit.font(.bodyStrong))
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(id + ".provider")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: kit.space(.s2)) { disclosureButtons(key: key, id: id, confirm: confirm, cancel: cancel) }
                VStack(alignment: .leading, spacing: kit.space(.s2)) {
                    disclosureButtons(key: key, id: id, confirm: confirm, cancel: cancel)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(id)
    }

    @ViewBuilder private func disclosureButtons(key: VoiceCaptureSettingsModel.Busy, id: String,
                                                confirm: @escaping @MainActor () async -> Void,
                                                cancel: @escaping @MainActor () -> Void) -> some View {
        actionButton(design.text(.ok), kind: .primary, busy: key, id: id + ".confirm", action: confirm)
        actionButton(design.text(.notNow), kind: .secondary, busy: nil, id: id + ".cancel",
                     disabled: model.busy.contains(key)) { cancel() }
    }

    private var errorLine: some View {
        Text(copy.errorGeneric)
            .font(.footnote)
            .foregroundStyle(atum.kitColor(.danger, scheme: scheme))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("capture.error")
    }

    /// The privacy note as one text per sentence. At AX3 in a 320 pt column
    /// the whole paragraph is taller than the screen, so no scroll position
    /// shows all of it; every sentence fits on screen, and VoiceOver reads
    /// them in order inside the one `capture.privacy` container.
    private var privacyFooter: some View {
        VStack(alignment: .leading, spacing: kit.space(.s1)) {
            ForEach(Array(Self.sentences(copy.hermesPrivacy).enumerated()), id: \.offset) { index, sentence in
                footer(sentence)
                    .accessibilityIdentifier("capture.privacy.\(index)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("capture.privacy")
    }

    /// `text` split at Foundation's sentence boundaries (UAX #29, so `。`
    /// ends a sentence too), trimmed; the whole text when it has none.
    static func sentences(_ text: String) -> [String] {
        var sentences: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sentence, _, _, _ in
            guard let sentence = sentence?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !sentence.isEmpty else { return }
            sentences.append(sentence)
        }
        return sentences.isEmpty ? [text] : sentences
    }

    private func footer(_ value: String) -> some View {
        Text(value)
            .font(.footnote)
            .foregroundStyle(atum.color(.soft, scheme: scheme))
            .textCase(nil)
    }

    @ViewBuilder private func actionButton(_ title: String, kind: AtumKitButtonStyle.Kind,
                                           busy key: VoiceCaptureSettingsModel.Busy?, id: String,
                                           disabled: Bool = false,
                                           action: @escaping @MainActor () async -> Void) -> some View {
        let isBusy = key.map { model.busy.contains($0) } ?? false
        VStack(alignment: .leading, spacing: kit.space(.s1)) {
            Button {
                Task { await action() }
            } label: {
                HStack(spacing: kit.space(.s2)) {
                    if isBusy { ProgressView().controlSize(.small) }
                    Text(title).lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                }
            }
            .buttonStyle(AtumKitButtonStyle(kind: kind, height: .regular))
            .disabled(isBusy || disabled)
            .accessibilityIdentifier(id)
            if let key, model.failed == key, !Self.inlineErrors(key) { errorLine }
        }
    }

    /// Commands show their error under the whole row instead.
    private static func inlineErrors(_ key: VoiceCaptureSettingsModel.Busy) -> Bool {
        if case .command = key { return true }
        return false
    }
}

// MARK: - Mic badge

/// The accent mic: 56 pt on the page header, 96 pt on the overlay (§3.4,
/// §3.5). Scales with Dynamic Type up to twice its size.
struct VoiceCaptureMicBadge: View {
    enum Size { case header, overlay }

    let design: LiveDesign
    let size: Size

    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .title) private var headerSide: CGFloat = 56
    @ScaledMetric(relativeTo: .largeTitle) private var overlaySide: CGFloat = 96

    var side: CGFloat { size == .header ? min(headerSide, 112) : min(overlaySide, 144) }

    var body: some View {
        let kit = design.kit
        Circle()
            .fill(kit.color(.ink, scheme: scheme))
            .frame(width: side, height: side)
            .overlay {
                Image(design.symbol("Mic"))
                    .resizable()
                    .scaledToFit()
                    .frame(width: side * 0.44, height: side * 0.44)
                    .foregroundStyle(kit.color(.onInk, scheme: scheme))
            }
            .accessibilityHidden(true)
    }
}

// MARK: - Confirmation card (§3.6)

struct VoiceCaptureConfirmationCard: View {
    let design: LiveDesign
    let model: VoiceCaptureSettingsModel
    let confirmation: VoiceCaptureSettingsState.Confirmation

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showsAll = false
    @State private var selection: String?

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }
    private var copy: CaptureCopy { CaptureCopy(design: design) }
    /// The chosen assistant, else the best candidate. Projection never lists
    /// a confirmation without one, but the card never traps if it did.
    private var recipient: String? { selection ?? confirmation.candidates.first }
    private var isBusy: Bool { model.busy.contains(.decision(confirmation.captureID)) }

    /// Long enough that twelve lines may cut it.
    private var isLong: Bool {
        confirmation.transcript.count > 480 || confirmation.transcript.split(separator: "\n").count > 12
    }

    var body: some View {
        VStack(alignment: .leading, spacing: kit.space(.s3)) {
            Text(confirmation.transcript)
                .font(.body)
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .lineLimit(showsAll ? nil : 12)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("capture.confirm.transcript")
            if isLong && !showsAll {
                Button(copy.confirmShowAll) { withMotion(.standard) { showsAll = true } }
                    .buttonStyle(.plain)
                    .font(kit.font(.bodyStrong))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .accessibilityIdentifier("capture.confirm.showAll")
            }
            if confirmation.candidates.count > 1, let recipient {
                Picker(selection: Binding(get: { recipient }, set: { selection = $0 })) {
                    ForEach(confirmation.candidates, id: \.self) { userID in
                        Text(model.state.agentName(userID)).tag(userID)
                    }
                } label: {
                    Text(model.state.agentName(recipient))
                }
                .pickerStyle(.menu)
                .tint(atum.color(.ink, scheme: scheme))
                .frame(minHeight: 44)
                .accessibilityIdentifier("capture.confirm.recipient")
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: kit.space(.s2)) { buttons }
                VStack(alignment: .leading, spacing: kit.space(.s2)) { buttons }
            }
            if model.failed == .decision(confirmation.captureID) {
                Text(copy.errorGeneric)
                    .font(.footnote)
                    .foregroundStyle(atum.kitColor(.danger, scheme: scheme))
                    .accessibilityIdentifier("capture.error")
            }
        }
        .padding(.vertical, kit.space(.s2))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("capture.confirm")
    }

    @ViewBuilder private var buttons: some View {
        if let recipient {
            Button {
                Task { await model.decide(confirmation, send: recipient) }
            } label: {
                buttonLabel(copy.confirmSend(model.state.agentName(recipient)))
            }
            .buttonStyle(AtumKitButtonStyle(kind: .primary, height: .regular))
            .disabled(isBusy)
            .accessibilityIdentifier("capture.confirm.send")
        }
        Button {
            Task { await model.decide(confirmation, send: nil) }
        } label: {
            buttonLabel(copy.confirmInbox)
        }
        .buttonStyle(AtumKitButtonStyle(kind: .secondary, height: .regular))
        .disabled(isBusy)
        .accessibilityIdentifier("capture.confirm.inbox")
    }

    /// One line at regular sizes; wraps at accessibility sizes instead of truncating.
    private func buttonLabel(_ title: String) -> some View {
        Text(title)
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)
    }
}

// MARK: - Spoken names sheet (§3.5 item 7, §2.5)

struct VoiceCaptureAliasesSheet: View {
    let design: LiveDesign
    let model: VoiceCaptureSettingsModel
    let agent: VoiceCaptureSettingsState.Agent

    static let maximum = 3

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @State private var aliases: [String]
    @State private var draft = ""
    @State private var problem: VoiceCaptureSettingsModel.AliasResult?
    @FocusState private var fieldFocused: Bool

    init(design: LiveDesign, model: VoiceCaptureSettingsModel, agent: VoiceCaptureSettingsState.Agent) {
        self.design = design
        self.model = model
        self.agent = agent
        _aliases = State(initialValue: agent.aliases)
    }

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }
    private var copy: CaptureCopy { CaptureCopy(design: design) }
    private var isBusy: Bool { model.busy.contains(.aliases(agent.userID)) }

    /// 2–40 characters once trimmed, and not already listed (the server
    /// normalises and checks the rest, §2.5).
    private var candidate: String? {
        let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (2...40).contains(value.count),
              !aliases.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame }) else { return nil }
        return value
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Array(aliases.enumerated()), id: \.element) { index, alias in
                        HStack(spacing: kit.space(.s3)) {
                            Text(alias)
                                .font(.body)
                                .foregroundStyle(atum.color(.ink, scheme: scheme))
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button {
                                Task { await save(aliases.filter { $0 != alias }) }
                            } label: {
                                Image(atum.symbol(.trash))
                                    .font(.body)
                                    .foregroundStyle(atum.kitColor(.danger, scheme: scheme))
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(isBusy)
                            .accessibilityLabel(copy.delete + ", " + alias)
                            .accessibilityIdentifier("capture.aliases.remove.\(index)")
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("capture.aliases.row")
                    }
                    if aliases.count < Self.maximum {
                        addRow
                    }
                } header: {
                    Text(agent.name)
                } footer: {
                    VStack(alignment: .leading, spacing: kit.space(.s2)) {
                        if let problem {
                            Text(problem == .conflict ? copy.aliasesConflict : copy.errorGeneric)
                                .font(.footnote)
                                .foregroundStyle(atum.kitColor(.danger, scheme: scheme))
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("capture.aliases.conflict")
                        }
                        Text(copy.aliasesFooter)
                            .font(.footnote)
                            .foregroundStyle(atum.color(.soft, scheme: scheme))
                    }
                    .textCase(nil)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(atum.color(.ground, scheme: scheme).ignoresSafeArea())
            .navigationTitle(copy.aliasesTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(copy.dismiss) { dismiss() }
                        .accessibilityIdentifier("capture.aliases.done")
                }
            }
        }
        .atumDesign(design)
        .accessibilityIdentifier("capture.aliases.sheet")
    }

    private var addRow: some View {
        HStack(spacing: kit.space(.s3)) {
            TextField(copy.aliasesAdd, text: $draft)
                .font(.body)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .focused($fieldFocused)
                .frame(minHeight: 44)
                .onSubmit { if !isBusy, let candidate { Task { await save(aliases + [candidate]) } } }
                .onChange(of: draft) { _, _ in if problem == .conflict { problem = nil } }
                .accessibilityIdentifier("capture.aliases.field")
            Button {
                if let candidate { Task { await save(aliases + [candidate]) } }
            } label: {
                Group {
                    if isBusy { ProgressView() } else {
                        Image(atum.symbol(.plus))
                            .font(.body.weight(.semibold))
                            .foregroundStyle(atum.color(.ink, scheme: scheme))
                    }
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(candidate == nil || isBusy)
            .accessibilityLabel(copy.aliasesAdd)
            .accessibilityIdentifier("capture.aliases.add")
        }
    }

    private func save(_ next: [String]) async {
        problem = nil
        let result = await model.saveAliases(next, for: agent.userID)
        switch result {
        case .saved:
            let added = next.count > aliases.count
            withMotion(.quick) { aliases = next }
            if added { draft = "" }
        case .conflict, .failed:
            problem = result
        }
    }
}

extension View {
    /// Mounted outside the stage switch, so Action Button completion has a
    /// presenter even while only the boot screen exists.
    func coldCaptureHistory(isPresented: Binding<Bool>, design: LiveDesign,
                            model: VoiceCaptureSettingsModel) -> some View {
        atumSheet(isPresented: isPresented) {
            NavigationStack {
                VoiceCaptureSettingsPage(design: design, model: model)
                    .id(ObjectIdentifier(model))
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(CaptureCopy(design: design).dismiss) { isPresented.wrappedValue = false }
                        }
                    }
            }
            .atumDesign(design)
        }
    }
}
