import AtumChat
import Foundation
import Observation

/// One foreground, private assistant conversation. The desk may discover
/// status before presenting a viewer. Only an explicit action acquires input.
@available(macOS 14.0, *)
@MainActor @Observable
public final class AgentScreen {
    public enum Phase: Equatable { case idle, connecting, watching, controlling, handingBack }
    public enum Problem: Equatable {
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
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var followDiscovery = false
    @ObservationIgnored private var wantsViewer = false
    @ObservationIgnored private var resumeControl = false
    @ObservationIgnored private var delay = 12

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
        askEventID: @escaping @MainActor () -> String?,
        supportsContinuation: @escaping @MainActor () -> Bool,
        continuationText: @escaping @MainActor () -> String,
        sendContinuation: @escaping @MainActor (String, String, String) async throws -> Void
    ) {
        self.init(scope: scope, transport: AgentScreenWebSocketTransport(scope: scope, accessToken: accessToken),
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

    public func takeControl() async {
        await run { owner, epoch in
            guard owner.wantsViewer, owner.frame != nil, let session = owner.sessionID,
                  let status = owner.status, status.running,
                  status.holder == .agent || status.viewerHasControl,
                  !owner.hasPendingContinuation else { return }
            owner.problem = nil
            try await owner.attach(.control(session: session, revision: status.controlRevision),
                                   mode: .control, epoch: epoch)
        }
    }

    @discardableResult
    public func sendInput(_ input: AgentScreenInput) -> Bool {
        guard valid(generation), inputEnabled, let stream, let frame else { return false }
        if case let .pointer(x, y, _) = input, Int(x) >= frame.width || Int(y) >= frame.height { return false }
        do { try stream.send(input); return true }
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
        resetWork(clean: true)
        schedule()
    }

    /// Drop network work and frames on background. A retry remains attached
    /// to this exact conversation and never sends on foreground activation.
    public func suspend() {
        guard !isStopped else { return }
        isSuspended = true
        wantsViewer = false
        followDiscovery = false
        resumeControl = false
        resetWork(clean: true)
        status = nil
        problem = nil
        sessionID = nil
        computerID = nil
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
        resetWork(clean: true)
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

    private func resetWork(clean: Bool) {
        generation = UUID()
        operation?.cancel()
        operation = nil
        timer?.cancel()
        timer = nil
        detach(clean: clean)
        isBusy = false
        handingBack = false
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
        if let pending, let ask = askEventID(), pending.ask != ask {
            self.pending = nil
            if problem == .continuationPending { problem = nil }
        }
        timer?.cancel()
        timer = nil
        isBusy = true
        let task = Task { [weak self] in
            guard let self, self.valid(epoch) else { return }
            defer {
                if self.valid(epoch) {
                    self.operation = nil
                    self.isBusy = false
                    self.handingBack = false
                    self.schedule()
                }
            }
            do {
                try await action(self, epoch)
                if self.valid(epoch), !self.attaching { self.delay = 12 }
            } catch {
                guard self.valid(epoch) else { return }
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
        }
        guard valid(epoch) else { return }
        guard incoming.isValid else { throw AgentScreenFailure.unavailable }
        guard accept(incoming) else { return }
        if !incoming.running {
            detach(clean: false)
            resumeControl = false
        } else if controlStreamRevision != nil && !hasControl {
            detach(clean: false)
            resumeControl = false
            problem = .controlMoved
        }
        guard incoming.running, wantsViewer, stream == nil, !hasPendingContinuation else { return }
        if resumeControl, let sessionID, incoming.viewerHasControl {
            try await attach(.control(session: sessionID, revision: incoming.controlRevision), mode: .control, epoch: epoch)
        } else {
            try await attach(.watch(session: sessionID), mode: .watch, epoch: epoch)
        }
    }

    @discardableResult
    private func accept(_ incoming: AgentScreenStatus) -> Bool {
        guard incoming.isValid, status.map({ incoming.controlRevision >= $0.controlRevision }) ?? true else {
            return false
        }
        status = incoming
        return true
    }

    private func attach(_ request: AgentScreenRequest, mode: AgentScreenMode, epoch: UUID) async throws {
        // A clean old-socket close can release the lease as we acquire it.
        detach(clean: false)
        attaching = true
        let reply = try await transport.open(request)
        guard valid(epoch) else { return }
        let minimumRevision: UInt64
        if case let .control(_, revision) = request { minimumRevision = revision } else { minimumRevision = 0 }
        guard reply.viewer.matches(scope, mode: mode, session: sessionID, computer: computerID) else {
            throw AgentScreenFailure.forbidden
        }
        guard reply.viewer.isUsable(at: now()) else { throw AgentScreenFailure.unavailable }
        guard reply.status.running, reply.status.controlRevision >= minimumRevision,
              mode == .watch || (reply.status.viewerHasControl && reply.status.holder == .human),
              accept(reply.status) else {
            throw AgentScreenFailure.staleRevision
        }
        sessionID = reply.viewer.sessionId
        computerID = reply.viewer.binding.computerId
        resumeControl = mode == .control
        let opened = try await transport.redeem(reply.viewer)
        guard valid(epoch) else { opened.close(clean: true); return }
        stream = opened
        controlStreamRevision = mode == .control ? reply.status.controlRevision : nil
        receive(opened, epoch: epoch)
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
                    self.resumeControl = false
                    self.problem = .evicted
                    if let status = self.status {
                        self.status = AgentScreenStatus(running: status.running, holder: .human,
                                                        controlRevision: status.controlRevision, viewerHasControl: false)
                    }
                } else {
                    self.problem = .streamLost
                }
                // Keep one timer across recurring quick disconnects and use a
                // fresh ticket only after the next session-scoped status.
                self.backOff()
            }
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
                if owner.valid(epoch), owner.stream != nil { owner.detach(clean: false) }
            }
            let reply = try await owner.transport.release(request)
            guard owner.valid(epoch) else { return }
            guard reply.continuation == nil, Self.confirmsRelease(reply, after: status.controlRevision)
            else { throw AgentScreenFailure.unavailable }
            owner.finishRelease(reply.status)
        }
    }

    private func continueAfterRelease(epoch: UUID) async throws {
        guard supportsContinuation() else { problem = .continuationUnavailable; return }
        guard canContinue, let ask = askEventID() else { return }
        if pending == nil {
            guard let sessionID, let status else { return }
            pending = PendingHandback(session: sessionID, revision: status.controlRevision, ask: ask,
                                      body: continuationText())
        }
        guard var intent = pending else { return }
        handingBack = true
        if intent.receipt == nil {
            let reply = try await transport.release(.handback(session: intent.session, revision: intent.revision, ask: ask))
            guard valid(epoch) else { return }
            guard Self.confirmsRelease(reply, after: intent.revision),
                  let receipt = reply.continuation, receipt.askEventId == ask, receipt.roomId == scope.roomID,
                  AgentScreenWire.isToken(receipt.transactionId) else {
                throw AgentScreenFailure.forbidden
            }
            finishRelease(reply.status)
            intent.receipt = receipt
            pending = intent
        }
        if status == nil {
            // A foreground retry can have a confirmed receipt and no local
            // status. Recheck the native lease before sending.
            let latest = try await transport.status(session: nil)
            guard valid(epoch) else { return }
            guard accept(latest) else { throw AgentScreenFailure.unavailable }
        }
        guard askEventID() == ask, let receipt = intent.receipt,
              status?.controlRevision == intent.revision + 1, status?.holder == .agent else {
            pending = nil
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
    }

    private func finishRelease(_ status: AgentScreenStatus) {
        accept(status)
        wantsViewer = false
        resumeControl = false
        detach(clean: false)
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
        case .staleRevision:
            problem = .controlMoved
            resumeControl = false
            pending = nil
            detach(clean: false)
        default:
            if hasPendingContinuation {
                problem = .continuationPending
                resumeControl = false
                detach(clean: false)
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
