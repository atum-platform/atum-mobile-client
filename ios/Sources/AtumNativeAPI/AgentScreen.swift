import AtumChat
import Foundation
import Observation

/// One foreground, private assistant conversation. The desk may discover
/// status before presenting a viewer. Only an explicit action acquires input.
@available(macOS 14.0, *)
@MainActor @Observable
public final class AgentScreen {
    public enum Phase: Equatable, Sendable { case idle, connecting, watching, controlling, handingBack }
    public enum Problem: Equatable, Sendable {
        case ownerOnly, unavailable, streamLost, evicted, controlMoved, continuationPending, continuationUnavailable
    }

    public let scope: AgentScreenScope
    public private(set) var status: AgentScreenStatus?
    public private(set) var frame: AgentScreenFrame?
    public private(set) var problem: Problem?
    public private(set) var isBusy = false
    public private(set) var isStopped = false
    public private(set) var isSuspended = false

    public var phase: Phase {
        if handingBack { return .handingBack }
        if frame != nil { return hasControl ? .controlling : .watching }
        return attaching ? .connecting : .idle
    }

    public var controlHeldElsewhere: Bool {
        status?.running == true && status?.holder == .human && status?.viewerHasControl == false
    }

    public var inputEnabled: Bool { !isStopped && !isSuspended && isCurrent() && hasControl && !handingBack && frame != nil }

    public var canContinue: Bool {
        guard !isStopped, !isSuspended, isCurrent(), supportsContinuation(), let ask = askEventID(),
              AgentScreenAsk.isEventID(ask), !sentAsks.contains(ask) else { return false }
        if let pending { return pending.ask == ask }
        return status?.running == true && status?.viewerHasControl == true && sessionID != nil
    }

    /// This chat can carry the continuation message (not a legacy encrypted room).
    public var continuationSupported: Bool { supportsContinuation() }

    /// The current exchange has an agent ask this phone could continue.
    public var hasAsk: Bool { askEventID().map(AgentScreenAsk.isEventID) ?? false }

    private var hasPendingContinuation: Bool { pending.map { $0.ask == askEventID() } ?? false }

    /// Leaving a lease confirmation in status alone never enables input.
    private var hasControl: Bool {
        status?.running == true && status?.holder == .human && status?.viewerHasControl == true
            && controlStreamRevision != nil && status?.controlRevision == controlStreamRevision
    }

    private let transport: any AgentScreenTransport
    private let isCurrent: @MainActor () -> Bool
    private let askEventID: @MainActor () -> String?
    private let supportsContinuation: @MainActor () -> Bool
    private let continuationText: @MainActor () -> String
    private let sendContinuation: @MainActor (_ askEventID: String, _ body: String, _ transactionID: String) async throws -> Void
    private let now: @MainActor () -> UInt64
    private let wait: @MainActor (Int) async throws -> Void

    private var sessionID: NativeID?
    private var computerID: NativeID?
    private var controlStreamRevision: UInt64?
    private var attaching = false
    private var handingBack = false
    private var pending: PendingHandback?
    private var sentAsks = Set<String>()

    @ObservationIgnored private var stream: (any AgentScreenStream)?
    @ObservationIgnored private var receiver: Task<Void, Never>?
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var detachedRelease: Task<Void, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var followDiscovery = false
    @ObservationIgnored private var wantsViewer = false
    @ObservationIgnored private var resumeControl = false
    @ObservationIgnored private var openingControl = false
    @ObservationIgnored private var delay = 12
    @ObservationIgnored private var controlLease: ControlLease?

    private struct ControlLease {
        let session: NativeID
        let revision: UInt64
        let release: @MainActor (UInt64) async throws -> AgentScreenReleaseReply

        func matches(_ status: AgentScreenStatus, session: NativeID?) -> Bool {
            self.session == session && status.running && status.viewerHasControl && revision == status.controlRevision
        }
    }

    private struct PendingHandback {
        let session: NativeID
        let revision: UInt64
        let ask: String
        let body: String
        var receipt: AgentScreenReleaseReply.Continuation?
    }

    public convenience init(
        scope: AgentScreenScope,
        isCurrent: @escaping @MainActor () -> Bool,
        accessToken: @escaping @MainActor () async throws -> String,
        cleanupToken: @escaping @MainActor () throws -> String,
        askEventID: @escaping @MainActor () -> String?,
        supportsContinuation: @escaping @MainActor () -> Bool,
        continuationText: @escaping @MainActor () -> String,
        sendContinuation: @escaping @MainActor (String, String, String) async throws -> Void
    ) {
        self.init(scope: scope, transport: AgentScreenWebSocketTransport(scope: scope, accessToken: accessToken, cleanupToken: cleanupToken),
                  isCurrent: isCurrent, askEventID: askEventID, supportsContinuation: supportsContinuation,
                  continuationText: continuationText, sendContinuation: sendContinuation,
                  now: AgentScreenWebSocketTransport.timeMillis,
                  wait: { try await Task.sleep(for: .seconds($0)) })
    }

    init(scope: AgentScreenScope, transport: any AgentScreenTransport,
         isCurrent: @escaping @MainActor () -> Bool,
         askEventID: @escaping @MainActor () -> String?,
         supportsContinuation: @escaping @MainActor () -> Bool = { true },
         continuationText: @escaping @MainActor () -> String,
         sendContinuation: @escaping @MainActor (String, String, String) async throws -> Void,
         now: @escaping @MainActor () -> UInt64,
         wait: @escaping @MainActor (Int) async throws -> Void) {
        self.scope = scope
        self.transport = transport
        self.isCurrent = isCurrent
        self.askEventID = askEventID
        self.supportsContinuation = supportsContinuation
        self.continuationText = continuationText
        self.sendContinuation = sendContinuation
        self.now = now
        self.wait = wait
    }

    deinit {
        receiver?.cancel()
        timer?.cancel()
        operation?.cancel()
    }

    /// One on-entry status read. While following an active exchange, keep
    /// probing at the viewer's cadence until a running display is discovered.
    public func discover(follow: Bool) async {
        followDiscovery = follow
        if status == nil || follow {
            await run { owner, epoch in try await owner.refresh(epoch: epoch) }
        } else {
            schedule()
        }
    }

    public func watch() async {
        await run { owner, epoch in
            owner.wantsViewer = true
            owner.resumeControl = false
            owner.problem = nil
            try await owner.refresh(epoch: epoch)
        }
    }

    /// Desktop's Reconnect (`pane.tsx` `attach(true)`): drop the stream
    /// without a clean close, so a confirmed lease survives, then dial again
    /// from fresh status. Control resumes only when status still confirms it.
    public func reconnect() async {
        await run { owner, epoch in
            owner.wantsViewer = true
            owner.problem = nil
            if let lease = owner.controlLease {
                // Refresh the cleanup credential while the owner still has
                // custody and the connected stream can still close cleanly.
                let attempt = try await owner.transport.prepareControl(session: lease.session, revision: lease.revision)
                guard owner.valid(epoch) else { return }
                if owner.controlLease?.session == lease.session, owner.controlLease?.revision == lease.revision {
                    owner.controlLease = ControlLease(session: lease.session, revision: lease.revision,
                                                      release: attempt.release)
                }
            }
            owner.detach(clean: false)
            try await owner.refresh(epoch: epoch)
        }
    }

    public func takeControl() async {
        await run { owner, epoch in
            guard owner.wantsViewer, owner.frame != nil, let session = owner.sessionID,
                  let status = owner.status, status.running,
                  !owner.hasPendingContinuation else { return }
            owner.problem = nil
            try await owner.attachControl(session: session, observed: status, epoch: epoch)
        }
    }

    @discardableResult
    public func sendInput(_ input: AgentScreenInput) -> Bool {
        guard valid(generation), hasControl, let stream, let frame else { return false }
        if handingBack {
            guard case .pointer(_, _, 0) = input else { return false }
        }
        let outgoing: AgentScreenInput
        if case let .pointer(x, y, buttons) = input, Int(x) >= frame.width || Int(y) >= frame.height {
            // The framebuffer can resize while a drag is held.
            guard buttons == 0, frame.width > 0, frame.height > 0 else { return false }
            outgoing = .pointer(x: UInt16(min(Int(x), frame.width - 1)),
                                y: UInt16(min(Int(y), frame.height - 1)), buttons: 0)
        } else {
            outgoing = input
        }
        do { try stream.send(outgoing); return true }
        catch { return false }
    }

    @discardableResult
    public func sendKeys(_ keysyms: [UInt32]) -> Bool {
        guard valid(generation), inputEnabled, let stream else { return false }
        do { try stream.sendKeys(keysyms); return true }
        catch { return false }
    }

    public func handBack() async { await relinquish(force: false) }
    public func forceRelease() async { await relinquish(force: true) }

    public func handBackAndContinue() async {
        await run { owner, epoch in try await owner.continueAfterRelease(epoch: epoch) }
    }

    /// An explicit pane close sends no Matrix message. Keep a pending receipt
    /// in this conversation for an explicit retry after reopening.
    public func closeViewer() {
        wantsViewer = false
        resumeControl = false
        resetWork()
        schedule()
    }

    /// Drop the viewer and frames on background. The app can give any
    /// outstanding lease cleanup time to finish before suspension.
    @discardableResult
    public func suspend() -> Task<Void, Never>? {
        guard !isStopped, !isSuspended else { return nil }
        let acquisition = openingControl ? operation : nil
        isSuspended = true
        wantsViewer = false
        followDiscovery = false
        resumeControl = false
        resetWork()
        status = nil
        problem = nil
        sessionID = nil
        computerID = nil
        return acquisition ?? detachedRelease
    }

    public func resume() {
        guard !isStopped, isSuspended else { return }
        isSuspended = false
        delay = 12
        _ = valid(generation)
    }

    /// Changing rooms, owner or device discards the engine and receipts.
    public func stop() {
        isStopped = true
        resetWork()
        status = nil
        problem = nil
        sessionID = nil
        computerID = nil
        pending = nil
        sentAsks.removeAll()
    }

    private func valid(_ epoch: UUID) -> Bool {
        guard !isStopped, !isSuspended, generation == epoch else { return false }
        guard isCurrent() else { stop(); return false }
        return true
    }

    private func resetWork() {
        generation = UUID()
        operation?.cancel()
        timer?.cancel()
        timer = nil
        releaseDetachedControl()
        detach(clean: true)
        controlLease = nil
        isBusy = false
        handingBack = false
    }

    /// A detached socket can't hand back. This request carries the original
    /// viewer, token and expected revision, so it cannot release a newer lease.
    @discardableResult
    private func releaseDetachedControl() -> Task<Void, Never>? {
        guard stream == nil, let lease = controlLease else { return detachedRelease }
        controlLease = nil
        resumeControl = false
        detachedRelease = Task { [weak self] in
            _ = try? await lease.release(lease.revision)
            self?.detachedRelease = nil
        }
        return detachedRelease
    }

    private func detach(clean: Bool) {
        stream?.close(clean: clean)
        stream = nil
        receiver?.cancel()
        receiver = nil
        frame = nil
        controlStreamRevision = nil
        attaching = false
    }

    private func run(_ action: @escaping @MainActor (AgentScreen, UUID) async throws -> Void) async {
        let epoch = generation
        guard valid(epoch) else { return }
        if let operation {
            await operation.value
            guard valid(epoch), self.operation == nil else { return }
        }
        if let detachedRelease {
            await detachedRelease.value
            guard valid(epoch), operation == nil else { return }
        }
        if let pending, let ask = askEventID(), pending.ask != ask {
            self.pending = nil
            if problem == .continuationPending { problem = nil }
        }
        timer?.cancel()
        timer = nil
        isBusy = true
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                // Reopening must wait for the previous operation to finish
                // rollback before it can reuse the viewer and revision.
                self.operation = nil
                self.isBusy = false
                self.handingBack = false
                self.schedule()
            }
            guard self.valid(epoch) else { return }
            do {
                try await action(self, epoch)
                if self.valid(epoch), !self.attaching { self.delay = 12 }
            } catch {
                guard self.valid(epoch) else { return }
                self.releaseDetachedControl()
                self.handleFailure(error)
            }
        }
        operation = task
        await task.value
    }

    private func schedule() {
        guard valid(generation), timer == nil, operation == nil, problem != .ownerOnly,
              wantsViewer || (followDiscovery && status?.running != true) else { return }
        let epoch = generation
        let seconds = delay
        let wait = wait
        timer = Task { [weak self] in
            do { try await wait(seconds) } catch { return }
            guard let self, self.valid(epoch), !Task.isCancelled else { return }
            self.timer = nil
            await self.run { owner, epoch in try await owner.refresh(epoch: epoch) }
        }
    }

    private func refresh(epoch: UUID) async throws {
        let incoming: AgentScreenStatus
        do {
            incoming = try await transport.status(session: sessionID)
        } catch AgentScreenFailure.forbidden where sessionID != nil {
            // A restarted controller can forget the viewer and reset epochs.
            guard valid(epoch) else { return }
            incoming = try await transport.status(session: nil)
            guard valid(epoch), incoming.isValid else { return }
            detach(clean: false)
            sessionID = nil
            computerID = nil
            status = nil
            resumeControl = false
            controlLease = nil
        }
        guard valid(epoch) else { return }
        guard incoming.isValid else { throw AgentScreenFailure.unavailable }
        guard accept(incoming) else { return }
        if let controlLease, !controlLease.matches(incoming, session: sessionID) {
            self.controlLease = nil
            resumeControl = false
        }
        if !incoming.running {
            detach(clean: false)
            resumeControl = false
        } else if controlStreamRevision != nil && !hasControl {
            detach(clean: false)
            resumeControl = false
            problem = .controlMoved
        }
        guard incoming.running, wantsViewer, stream == nil,
              !hasPendingContinuation || pending?.receipt != nil else { return }
        if resumeControl, let controlLease {
            do {
                try await attachControl(session: controlLease.session, observed: incoming, epoch: epoch)
                return
            } catch AgentScreenFailure.staleRevision {
                guard valid(epoch) else { return }
                problem = .controlMoved
            }
        } else {
            await releaseDetachedControl()?.value
        }
        try await attachWatch(epoch: epoch)
    }

    @discardableResult
    private func accept(_ incoming: AgentScreenStatus) -> Bool {
        guard incoming.isValid, status.map({ incoming.controlRevision >= $0.controlRevision }) ?? true else {
            return false
        }
        status = incoming
        return true
    }

    private func attachWatch(epoch: UUID) async throws {
        guard valid(epoch), wantsViewer, stream == nil, status?.running == true else { return }
        attaching = true
        let reply = try await transport.openWatch(session: sessionID)
        _ = try await attach(reply, mode: .watch, controlRevision: nil, epoch: epoch)
    }

    private func attachControl(session: NativeID, observed: AgentScreenStatus, epoch: UUID) async throws {
        // Hermes keeps the revision for the same holder and advances it once
        // on takeover. This also bounds rollback after a lost open reply.
        let acquiredRevision = observed.controlRevision + (observed.viewerHasControl ? 0 : 1)
        guard acquiredRevision <= AgentScreenWire.maxInteger else { throw AgentScreenFailure.unavailable }
        let attempt = try await transport.prepareControl(session: session, revision: observed.controlRevision)
        guard valid(epoch) else { return }
        // A clean old-socket close can release the lease as we acquire it.
        detach(clean: false)
        // From here, the acquisition owns rollback until the new stream is installed.
        let replacesLease = controlLease?.matches(observed, session: session) == true
        controlLease = nil
        attaching = true
        openingControl = true
        defer { openingControl = false }

        let failure: Error?
        do {
            // Do not cancel a sent mutation on teardown. Let it settle before
            // querying the original viewer, even if its reply is lost.
            let reply = try await Task {
                guard self.valid(epoch) else { throw CancellationError() }
                return try await attempt.open()
            }.value
            if try await attach(reply, mode: .control, controlRevision: acquiredRevision, epoch: epoch) {
                controlLease = ControlLease(session: session, revision: acquiredRevision, release: attempt.release)
                return
            }
            failure = nil
        } catch {
            failure = error
        }
        await Task {
            if replacesLease {
                _ = try? await attempt.release(acquiredRevision)
            } else {
                await attempt.rollback(revision: acquiredRevision)
            }
        }.value
        if valid(epoch) { resumeControl = false }
        if let failure { throw failure }
    }

    private func attach(_ reply: AgentScreenOpenReply, mode: AgentScreenMode, controlRevision: UInt64?,
                        epoch: UUID) async throws -> Bool {
        guard valid(epoch) else { return false }
        guard reply.viewer.matches(scope, mode: mode, session: sessionID, computer: computerID) else {
            throw AgentScreenFailure.forbidden
        }
        guard reply.viewer.isUsable(at: now()) else { throw AgentScreenFailure.unavailable }
        guard reply.status.running,
              controlRevision == nil || (reply.status.viewerHasControl && reply.status.controlRevision == controlRevision),
              accept(reply.status) else {
            throw AgentScreenFailure.staleRevision
        }
        sessionID = reply.viewer.sessionId
        computerID = reply.viewer.binding.computerId
        resumeControl = mode == .control
        let opened = try await transport.redeem(reply.viewer)
        guard valid(epoch) else {
            opened.close(clean: mode == .watch)
            return false
        }
        stream = opened
        controlStreamRevision = controlRevision
        receive(opened, epoch: epoch)
        return true
    }

    private func receive(_ opened: any AgentScreenStream, epoch: UUID) {
        receiver = Task { [weak self] in
            do {
                while !Task.isCancelled {
                    let frame = try await opened.nextFrame()
                    guard let self, self.valid(epoch), self.stream === opened, !Task.isCancelled else { return }
                    self.frame = frame
                    self.attaching = false
                    if self.problem == .streamLost || self.problem == .unavailable { self.problem = nil }
                }
            } catch {
                guard let self, self.valid(epoch), self.stream === opened, !Task.isCancelled else { return }
                let code = (error as? AgentScreenDisconnected)?.code
                self.detach(clean: false)
                if code == 4000 {
                    self.recordEviction()
                } else {
                    self.problem = .streamLost
                }
                // Keep one timer across recurring quick disconnects and use a
                // fresh ticket only after the next session-scoped status.
                self.backOff()
            }
        }
    }

    private func recordEviction() {
        resumeControl = false
        controlLease = nil
        problem = .evicted
        if let status {
            self.status = AgentScreenStatus(running: status.running, holder: .human,
                                            controlRevision: status.controlRevision, viewerHasControl: false)
        }
    }

    private func relinquish(force: Bool) async {
        await run { owner, epoch in
            guard let status = owner.status, status.holder == .human else { return }
            let request: AgentScreenRequest
            if force {
                request = .forceRelease(revision: status.controlRevision)
            } else {
                guard let session = owner.sessionID, status.viewerHasControl else { return }
                request = .release(session: session, revision: status.controlRevision)
            }
            owner.handingBack = true
            owner.resumeControl = false
            owner.pending = nil
            defer {
                // A lost reply leaves the native outcome unknown. Never
                // resume input using the pre-release lease confirmation.
                if owner.valid(epoch), owner.controlStreamRevision != nil { owner.detach(clean: false) }
            }
            let reply = try await owner.transport.release(request)
            guard owner.valid(epoch) else { return }
            guard reply.continuation == nil, Self.confirmsRelease(reply, after: status.controlRevision)
            else { throw AgentScreenFailure.unavailable }
            owner.finishRelease(reply.status)
            try await owner.attachWatch(epoch: epoch)
        }
    }

    private func continueAfterRelease(epoch: UUID) async throws {
        guard supportsContinuation() else { problem = .continuationUnavailable; return }
        guard canContinue, let ask = askEventID() else { return }
        let retrying = pending != nil
        if pending == nil {
            guard let sessionID, let status else { return }
            pending = PendingHandback(session: sessionID, revision: status.controlRevision, ask: ask,
                                      body: continuationText())
        }
        guard var intent = pending else { return }
        handingBack = true
        let reply = try await transport.release(.handback(session: intent.session, revision: intent.revision, ask: ask))
        guard valid(epoch) else { return }
        guard Self.confirmsRelease(reply, after: intent.revision),
              let receipt = reply.continuation, receipt.askEventId == ask, receipt.roomId == scope.roomID,
              AgentScreenWire.isToken(receipt.transactionId), intent.receipt == nil || intent.receipt == receipt else {
            throw AgentScreenFailure.forbidden
        }
        finishRelease(reply.status)
        intent.receipt = receipt
        pending = intent
        if retrying {
            // A replay can carry a historical receipt. Read the live lease
            // even when the last local poll still shows the released revision.
            let latest = try await transport.status(session: intent.session)
            guard valid(epoch) else { return }
            guard latest.isValid else { throw AgentScreenFailure.unavailable }
            guard accept(latest), latest.controlRevision == reply.status.controlRevision, latest.holder == .agent else {
                throw AgentScreenFailure.staleRevision
            }
        }
        guard status?.controlRevision == reply.status.controlRevision, status?.holder == .agent else {
            throw AgentScreenFailure.staleRevision
        }
        guard askEventID() == ask else {
            pending = nil
            try await attachWatch(epoch: epoch)
            return
        }
        do {
            try await sendContinuation(ask, intent.body, receipt.transactionId)
        } catch {
            if valid(epoch) { problem = .continuationPending }
            throw AgentScreenFailure.unavailable
        }
        guard valid(epoch) else { return }
        sentAsks.insert(ask)
        pending = nil
        problem = nil
        try await attachWatch(epoch: epoch)
    }

    private func finishRelease(_ status: AgentScreenStatus) {
        accept(status)
        resumeControl = false
        controlLease = nil
        if controlStreamRevision != nil { detach(clean: false) }
        problem = nil
    }

    private static func confirmsRelease(_ reply: AgentScreenReleaseReply, after revision: UInt64) -> Bool {
        reply.released && reply.status.isValid && reply.status.holder == .agent && !reply.status.viewerHasControl
            && revision < AgentScreenWire.maxInteger && reply.status.controlRevision == revision + 1
    }

    private func handleFailure(_ error: Error) {
        let failure = error as? AgentScreenFailure
        attaching = false
        switch failure {
        case .forbidden, .invalidRequest:
            problem = .ownerOnly
            pending = nil
            detach(clean: true)
            controlLease = nil
        case .staleRevision:
            problem = .controlMoved
            resumeControl = false
            pending = nil
            if controlStreamRevision != nil { detach(clean: false) }
        case nil where (error as? AgentScreenDisconnected)?.code == 4000:
            recordEviction()
        default:
            if hasPendingContinuation {
                problem = .continuationPending
                resumeControl = false
                if controlStreamRevision != nil { detach(clean: false) }
            } else if stream == nil {
                problem = .unavailable
            }
        }
        delay = min(delay * 2, 60)
    }

    private func backOff() {
        delay = min(delay * 2, 60)
        timer?.cancel()
        timer = nil
        schedule()
    }
}
