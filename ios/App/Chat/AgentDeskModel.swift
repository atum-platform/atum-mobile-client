import AtumNativeAPI
import Foundation
import Observation

/// The agent's desk's host state (W4-E3, desktop #51 `useOwnFiles` and
/// `useAgentSchedule`): its routines with their switches, and one folder of its
/// own files at a time. The page draws it; every host call goes through
/// `AgentDeskActions`, which checks the account, agent and Hermes runtime
/// before each send.
///
/// - Files: a folder is shown only once its listing arrives (the shown path and
///   its rows never disagree). The Shell admits one `files` read per agent every
///   10 s (platform migration 0471), so a busy reply is asked again after the
///   cooldown while that folder is still the one asked for. Confirmed listings
///   are kept for Back.
/// - Controls: one at a time, as the room mutation queue serializes a room
///   field (`RoomMutationQueue.swift:8`): every schedule switch is disabled
///   while one settles, so Pause and the routines reach the host in order. A
///   refusal undoes only what that control moved; an ambiguous failure reads
///   the host's schedule again.
@MainActor
@Observable
final class AgentDeskModel {
    enum Problem: Equatable { case failed, stopped }
    private enum ScheduleState { case confirmed, unconfirmed, refreshAvailable }

    private(set) var jobs: [HostAgentDesk.Job]?
    /// The host listed only some routines (`truncated`), and how many it
    /// left out when it says (`remaining`).
    private(set) var routinesTruncated = false
    private(set) var routinesRemaining: Int64?
    private(set) var problem: Problem?
    /// Nothing is confirmed until a host read lands, so a failed entry read also offers Refresh.
    private var scheduleState: ScheduleState = .unconfirmed
    /// A control is on its way to the host: every schedule switch waits.
    private(set) var controlPending = false
    /// Live third-party AI consent gate synced from `AgentDeskPage`. Defaults to
    /// `true` so standalone hosts and unit tests keep existing behavior.
    private(set) var aiConsentAllowed = true
    /// The folder whose listing is shown (nil: the agent's home).
    private(set) var ownPath: String?
    private(set) var ownView: HostAgentDesk.Files?
    /// The folder asked for, shown once its listing arrives.
    private(set) var ownTarget: String?

    private let actions: AgentDeskActions
    private let readRetryDelay: Duration
    private let controlRetryDelay: Duration
    @ObservationIgnored private var ownCache: [String: HostAgentDesk.Files] = [:]
    @ObservationIgnored private var ownTask: Task<Void, Never>?
    @ObservationIgnored private var controlTask: Task<Void, Never>?
    @ObservationIgnored private var controlToken: UInt64 = 0
    @ObservationIgnored private var aiConsentGeneration: UInt64 = 0
    @ObservationIgnored private var pendingControlRollback: (control: HostAgentDesk.Control, before: [HostAgentDesk.Job])?
    @ObservationIgnored private var waitingForControlRetry = false
    @ObservationIgnored private var scheduleTask: Task<Void, Never>?
    @ObservationIgnored private var started = false

    init(actions: AgentDeskActions,
         readRetryDelay: Duration = HostAgentDesk.readRetryDelay,
         controlRetryDelay: Duration = HostAgentDesk.controlRetryDelay) {
        self.actions = actions
        self.readRetryDelay = readRetryDelay
        self.controlRetryDelay = controlRetryDelay
    }

    var canControl: Bool { actions.control != nil && !(jobs ?? []).isEmpty }
    var controlsDisabled: Bool { controlPending || scheduleState != .confirmed }
    var canRefreshSchedule: Bool { scheduleState == .refreshAvailable && actions.schedule != nil }

    /// Desktop shows its own files only while the folder has rows or is a subfolder.
    var shownOwnView: HostAgentDesk.Files? {
        guard let ownView, !ownView.rows.isEmpty || ownPath != nil else { return nil }
        return ownView
    }

    // MARK: Lifecycle

    func appear() {
        guard !started else { return }
        started = true
        startScheduleRead()
        load(ownPath)
    }

    /// Updates live AI provider consent; any revocation or transition bumps
    /// `aiConsentGeneration` so an already in-flight attempt can never retry
    /// on a later `.busy` reply even if consent is restored before the reply
    /// arrives, and revoking while sleeping for a cooldown retry aborts and
    /// rolls back synchronously.
    func setAIConsentAllowed(_ allowed: Bool) {
        if allowed != aiConsentAllowed || !allowed {
            aiConsentGeneration &+= 1
        }
        aiConsentAllowed = allowed
        if !allowed, waitingForControlRetry {
            let task = controlTask
            let token = controlToken
            if let rollback = pendingControlRollback {
                abortOwnedControl(token: token, control: rollback.control, before: rollback.before)
            } else {
                controlToken &+= 1
                waitingForControlRetry = false
                controlTask = nil
                controlPending = false
            }
            task?.cancel()
        }
    }

    /// The desk left the screen: nothing it started is sent any more, not even
    /// a control's delayed retry (desktop skips the retry after unmount). Any
    /// pending optimistic control is rolled back so dismissal never leaves an
    /// unconfirmed toggle change in place.
    func disappear() {
        started = false
        scheduleTask?.cancel()
        ownTask?.cancel()
        ownTask = nil
        ownTarget = ownPath
        waitingForControlRetry = false
        if let controlTask {
            if let rollback = pendingControlRollback {
                undo(rollback.control, rollback.before)
            }
            controlToken &+= 1
            controlTask.cancel()
            self.controlTask = nil
            controlPending = false
            scheduleState = .unconfirmed
        }
        pendingControlRollback = nil
    }

    // MARK: Files

    func open(_ path: String?) {
        // The same folder already on its way keeps its place in the cooldown.
        if ownTask != nil, path == ownTarget { return }
        load(path)
    }

    func back() {
        let path = HostAgentDesk.parent(of: ownPath)
        if let cached = ownCache[Self.key(path)] {
            ownTask?.cancel()
            ownTask = nil
            ownTarget = path
            ownPath = path
            ownView = cached
        } else {
            open(path)
        }
    }

    private func load(_ path: String?) {
        ownTask?.cancel()
        ownTarget = path
        ownTask = Task { [weak self] in await self?.listFolder(path) }
    }

    private func listFolder(_ path: String?) async {
        guard let list = actions.files else { return }
        while !Task.isCancelled {
            let outcome = await list(path)
            guard !Task.isCancelled, ownTarget == path else { return }
            switch outcome {
            case let .listed(files):
                ownCache[Self.key(path)] = files
                ownPath = path
                ownView = files
                ownTask = nil
                return
            case .busy:
                do { try await Task.sleep(for: readRetryDelay) } catch { return }
            case .cancelled, .failed:
                // A refused home reads as none; a cancelled read keeps the shown listing.
                if outcome == .failed, path == nil, ownPath == nil { ownView = nil }
                ownTarget = ownPath
                ownTask = nil
                return
            }
        }
    }

    private static func key(_ path: String?) -> String { path ?? "" }

    // MARK: Schedule

    func refreshSchedule() {
        guard started, canRefreshSchedule else { return }
        startScheduleRead(manual: true)
    }

    private func startScheduleRead(manual: Bool = false) {
        if scheduleState == .refreshAvailable { scheduleState = .unconfirmed }
        scheduleTask = Task { [weak self] in await self?.readSchedule(clearingProblem: manual) }
    }

    /// An entry or reconciliation read can land inside the host's cooldown.
    /// A manual Refresh shows the host's schedule as the answer, so it clears the earlier failure.
    private func readSchedule(clearingProblem: Bool = false) async {
        guard let read = actions.schedule else { return }
        defer {
            if !Task.isCancelled, scheduleState == .unconfirmed {
                scheduleState = .refreshAvailable
            }
        }
        for attempt in 0...1 {
            guard !Task.isCancelled else { return }
            do {
                guard let schedule = try await read(), !Task.isCancelled else { return }
                jobs = schedule.jobs
                routinesTruncated = schedule.truncated
                routinesRemaining = schedule.remaining
                scheduleState = .confirmed
                if clearingProblem { problem = nil }
                return
            } catch is HostAgentDesk.ReadBusy where attempt == 0 {
                do { try await Task.sleep(for: readRetryDelay) } catch { return }
            } catch {
                return
            }
        }
    }

    /// Optimistic: the switch moves at once and rolls back if the host refuses
    /// or changes nothing; a busy reply (the shared cooldown) is retried once.
    func run(_ control: HostAgentDesk.Control) {
        guard aiConsentAllowed, !controlsDisabled, let send = actions.control, let before = jobs else { return }
        // An entry read from a previous schedule must not overwrite this control.
        scheduleTask?.cancel()
        problem = nil
        controlPending = true
        controlToken &+= 1
        let token = controlToken
        let consentGeneration = aiConsentGeneration
        pendingControlRollback = (control, before)
        jobs = HostAgentDesk.optimistic(control, before)
        controlTask = Task { [weak self] in
            var retried = false
            while true {
                if let model = self {
                    guard model.controlToken == token else { return }
                    if Task.isCancelled || !model.aiConsentAllowed || model.aiConsentGeneration != consentGeneration {
                        model.abortOwnedControl(token: token, control: control, before: before)
                        return
                    }
                } else {
                    return
                }
                let outcome = await send(control)
                guard let self, self.controlToken == token else { return }
                if Task.isCancelled {
                    self.abortOwnedControl(token: token, control: control, before: before)
                    return
                }
                switch HostAgentDesk.resolve(outcome, for: control, retried: retried) {
                case .keep:
                    break
                case .rollBack:
                    self.undo(control, before)
                case .rollBackStopped:
                    self.undo(control, before)
                    self.problem = .stopped
                case .rollBackFailed:
                    self.problem = .failed
                    // It may have reached the host: the host's schedule decides.
                    if outcome == .failed {
                        self.scheduleState = .unconfirmed
                        await self.readSchedule()
                        guard self.controlToken == token else { return }
                    } else {
                        self.undo(control, before)
                    }
                case .retryAfterCooldown:
                    if !self.aiConsentAllowed || self.aiConsentGeneration != consentGeneration || Task.isCancelled {
                        self.abortOwnedControl(token: token, control: control, before: before)
                        return
                    }
                    retried = true
                    self.waitingForControlRetry = true
                    do {
                        defer {
                            if self.controlToken == token { self.waitingForControlRetry = false }
                        }
                        try await Task.sleep(for: self.controlRetryDelay)
                    } catch {
                        if self.controlToken == token {
                            self.abortOwnedControl(token: token, control: control, before: before)
                        }
                        return
                    }
                    continue
                }
                guard self.controlToken == token else { return }
                if Task.isCancelled {
                    self.abortOwnedControl(token: token, control: control, before: before)
                    return
                }
                self.pendingControlRollback = nil
                self.controlPending = false
                self.controlTask = nil
                return
            }
        }
    }

    private func abortOwnedControl(token: UInt64, control: HostAgentDesk.Control, before: [HostAgentDesk.Job]) {
        guard controlToken == token else { return }
        controlToken &+= 1
        waitingForControlRetry = false
        pendingControlRollback = nil
        controlTask = nil
        controlPending = false
        undo(control, before)
    }

    private func undo(_ control: HostAgentDesk.Control, _ before: [HostAgentDesk.Job]) {
        guard let jobs else { return }
        self.jobs = HostAgentDesk.rollBack(control, from: before, in: jobs)
    }
}
