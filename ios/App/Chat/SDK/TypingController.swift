import AtumChat
import AtumNativeAPI
import Foundation
import MatrixRustSDK

// Typing in and out for one open room (plan B10–B12, §2.2). The rules are
// AtumChat's `TypingNames` and `TypingNoticePolicy`; this file only wires them
// to the SDK. Real signals only: the names come from the room's typing
// listener, never from a guess that an agent is working.

/// What a `ConversationStore` needs from typing. The store owns one per open
/// chat and closes it when the chat closes.
@MainActor
protocol TypingControlling: AnyObject {
    var participants: [TypingParticipant] { get }
    var onParticipantsChange: (@MainActor ([TypingParticipant]) -> Void)? { get set }
    /// The owner's activity switch changed while the chat is open.
    func setShareActivity(_ sharing: Bool)
    /// The composer's draft changed (B12; people and group rooms only).
    func draftChanged(_ text: String)
    /// The draft was sent.
    func messageSent()
    /// The chat closed: typing out stops and the listener goes.
    func close()
}

/// The SDK side: `Room.subscribeToTypingNotifications` in,
/// `Room.typingNotice(isTyping:)` out.
@MainActor
final class TypingController: TypingControlling {
    private(set) var participants: [TypingParticipant] = []
    var onParticipantsChange: (@MainActor ([TypingParticipant]) -> Void)?

    private let room: Room
    private var observer: RoomTypingObserver?
    private var ignoredUsers: TypingIgnoredUsers?
    /// The owner's `io.atum.desktop.share_activity`: off sends no public
    /// typing notice at all (§9.1). It follows the setting while a chat is
    /// open; turning it off ends an outstanding notice.
    private var shareActivity: Bool
    private var notice: TypingNoticePolicy
    /// One sleeping task ends a pause. A keystroke only moves
    /// `armedPauseDeadline`; the task wakes, sees a later deadline and sleeps
    /// again, instead of being cancelled and made anew for every key.
    private var pauseTimer: Task<Void, Never>?
    private var armedPauseDeadline: TimeInterval?
    private var noticeTail: Task<Void, Never>?
    private var closed = false

    /// `roomTitle` is the title the chat's header shows (the agent's or
    /// bot's name in their rooms).
    init(room: Room, kind: RoomKind, roomTitle: String?, shareActivity: Bool,
         client: Client?, knownNames: [String: String], agentUserIDs: Set<String>) {
        self.room = room
        self.shareActivity = shareActivity
        notice = TypingNoticePolicy(kind: kind)
        guard let client, room.membership() == .joined else { return }
        observer = RoomTypingObserver(room: room, kind: kind, roomTitle: roomTitle,
                                      resolvesProfiles: true, knownNames: knownNames,
                                      agentUserIDs: agentUserIDs) { [weak self] participants in
            guard let self else { return }
            if self.participants.isEmpty, !participants.isEmpty {
                ProbeLog.mark(.typingShown, fields: ["count": String(min(participants.count, 9))])
            }
            self.participants = participants
            self.onParticipantsChange?(participants)
        }
        ignoredUsers = TypingIgnoredUsers(client: client) { [weak self] ids in
            self?.observer?.updateIgnored(ids)
        }
    }

    func draftChanged(_ text: String) {
        guard !closed, shareActivity else { return }
        // Membership is an SDK call: asked only when a notice would go out.
        let room = room
        perform(notice.draftChanged(text, now: Self.now, isJoined: { room.membership() == .joined }))
        schedulePause()
    }

    func messageSent() {
        guard !closed else { return }
        perform(notice.sent())
        schedulePause()
    }

    func setShareActivity(_ sharing: Bool) {
        guard shareActivity != sharing else { return }
        shareActivity = sharing
        guard !sharing else { return }
        perform(notice.left())
        cancelPause()
    }

    func updateLabels(knownNames: [String: String], agentUserIDs: Set<String>) {
        observer?.updateLabels(knownNames: knownNames, agentUserIDs: agentUserIDs)
    }

    func close() {
        guard !closed else { return }
        perform(notice.left())
        closed = true
        cancelPause()
        ignoredUsers = nil
        observer = nil
        participants = []
    }

    // MARK: Typing out

    /// Notices go out one at a time, in order, so a `false` never overtakes
    /// the `true` before it.
    private func perform(_ call: TypingNoticePolicy.Call) {
        let isTyping: Bool
        switch call {
        case .none: return
        case .typing: isTyping = true
        case .stopped: isTyping = false
        }
        let previous = noticeTail
        let room = room
        noticeTail = Task {
            await previous?.value
            try? await room.typingNotice(isTyping: isTyping)
        }
    }

    /// Arms the pause for the policy's deadline. The policy's deadline only
    /// moves later while a notice is out, so a running timer just picks up
    /// the new one when it wakes; an earlier one starts a new timer.
    private func schedulePause() {
        guard let deadline = notice.pauseDeadline else {
            cancelPause()
            return
        }
        let armed = armedPauseDeadline
        armedPauseDeadline = deadline
        if pauseTimer != nil, let armed, armed <= deadline { return }
        pauseTimer?.cancel()
        pauseTimer = Task { @MainActor [weak self] in
            while true {
                guard let wake = self?.armedPauseDeadline else { return }
                try? await Task.sleep(for: .seconds(max(0, wake - Self.now)))
                guard !Task.isCancelled, let controller = self else { return }
                guard let deadline = controller.armedPauseDeadline else { return }
                // A keystroke moved the deadline while this slept.
                if deadline > Self.now { continue }
                controller.pauseTimer = nil
                controller.armedPauseDeadline = nil
                controller.perform(controller.notice.tick(now: Self.now))
                controller.schedulePause()
                return
            }
        }
    }

    private func cancelPause() {
        pauseTimer?.cancel()
        pauseTimer = nil
        armedPauseDeadline = nil
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
}

/// The receive side is shared by Home and the open conversation. The SDK's
/// sync-only message listener excludes pagination and timeline cache replay.
@MainActor
final class RoomTypingObserver {
    private let room: Room
    private let ownUserID: String
    private let kind: RoomKind
    private let roomTitle: String?
    private let resolvesProfiles: Bool
    private let onChange: @MainActor ([TypingParticipant]) -> Void
    private var knownNames: [String: String]
    private var agentUserIDs: Set<String>
    private var participants: [TypingParticipant] = []
    private var ignoredUserIDs: Set<String>?
    private var activity = RoomTypingActivity()
    private var profiles: [String: RoomMember] = [:]
    private var profileTasks: [String: Task<Void, Never>] = [:]
    private var observer: Task<Void, Never>?
    private var typingHandle: TaskHandle?
    private var messageHandle: TaskHandle?

    init(room: Room, kind: RoomKind, roomTitle: String? = nil, resolvesProfiles: Bool,
         knownNames: [String: String] = [:], agentUserIDs: Set<String> = [],
         onChange: @escaping @MainActor ([TypingParticipant]) -> Void) {
        self.room = room
        ownUserID = room.ownUserId()
        self.kind = kind
        self.roomTitle = MobileSenderLabelPolicy.label(senderID: "", profileDisplayName: roomTitle, knownNames: [:])
        self.resolvesProfiles = resolvesProfiles
        self.knownNames = knownNames
        self.agentUserIDs = agentUserIDs
        self.onChange = onChange

        let (events, continuation) = AsyncStream.makeStream(of: RoomTypingListener.Signal.self)
        let listener = RoomTypingListener(continuation: continuation)
        messageHandle = room.subscribeToMessageLikeEvents(
            eventType: messageLikeEventTypeFromString(s: "m.room.message"), listener: listener)
        typingHandle = room.subscribeToTypingNotifications(listener: listener)
        observer = Task { [weak self] in
            for await event in events {
                guard !Task.isCancelled, let self else { return }
                self.receive(event)
            }
        }
    }

    deinit {
        typingHandle?.cancel()
        messageHandle?.cancel()
        observer?.cancel()
        for task in profileTasks.values { task.cancel() }
    }

    func updateIgnored(_ ids: Set<String>?) {
        ignoredUserIDs = ids
        if let ids {
            activity.replace(activity.userIDs, ownUserID: ownUserID, ignoredUserIDs: ids,
                             isJoined: room.membership() == .joined)
        }
        publish()
    }

    func updateLabels(knownNames: [String: String], agentUserIDs: Set<String>) {
        self.knownNames = knownNames
        self.agentUserIDs = agentUserIDs
        publish()
    }

    private func receive(_ event: RoomTypingListener.Signal) {
        switch event {
        case let .typing(ids):
            activity.replace(ids, ownUserID: ownUserID, ignoredUserIDs: ignoredUserIDs ?? [],
                             isJoined: room.membership() == .joined)
        case let .message(sender):
            activity.messageReceived(from: sender)
        }
        publish()
    }

    private func publish() {
        let userIDs = activity.visibleUserIDs(ignoredUserIDs: ignoredUserIDs, isJoined: room.membership() == .joined)
        let next = TypingNames.participants(userIDs, kind: kind, roomTitle: roomTitle, name: { id in
            MobileSenderLabelPolicy.label(senderID: id, profileDisplayName: profiles[id]?.displayName,
                                          knownNames: knownNames)
        }, avatarURI: { profiles[$0]?.avatarUrl }, isAgent: { agentUserIDs.contains($0) })
        if next != participants {
            participants = next
            onChange(next)
        }
        guard resolvesProfiles else { return }
        for id in userIDs where profiles[id] == nil && profileTasks[id] == nil {
            profileTasks[id] = Task { [weak self, room] in
                let profile = try? await room.member(userId: id)
                guard !Task.isCancelled, let self else { return }
                self.profileTasks[id] = nil
                if let profile {
                    self.profiles[id] = profile
                    self.publish()
                }
            }
        }
    }
}

/// One FIFO bridges both SDK callbacks to the main actor, so a message
/// callback clears its sender after any older typing callback.
private final class RoomTypingListener: TypingNotificationsListener, RoomMessageLikeEventsListener {
    enum Signal: Sendable {
        case typing([String])
        case message(String)
    }

    let continuation: AsyncStream<Signal>.Continuation

    init(continuation: AsyncStream<Signal>.Continuation) {
        self.continuation = continuation
    }

    func call(typingUserIds: [String]) { continuation.yield(.typing(typingUserIds)) }
    func onEvent(event: RoomMessageLikeEvent) { continuation.yield(.message(event.sender)) }
}

/// One account-level ignored-user watch per Home watcher or open transcript.
/// The SDK delivers its initial snapshot as well as later account updates.
@MainActor
final class TypingIgnoredUsers {
    private let task: Task<Void, Never>
    private let handle: TaskHandle

    init(client: Client, onChange: @escaping @MainActor (Set<String>) -> Void) {
        let (updates, continuation) = AsyncStream.makeStream(of: [String].self, bufferingPolicy: .bufferingNewest(1))
        handle = client.subscribeToIgnoredUsers(listener: TypingIgnoredUsersListener(continuation: continuation))
        task = Task {
            for await ids in updates {
                guard !Task.isCancelled else { return }
                onChange(Set(ids))
            }
        }
    }

    deinit {
        task.cancel()
        handle.cancel()
    }
}

private final class TypingIgnoredUsersListener: IgnoredUsersListener {
    let continuation: AsyncStream<[String]>.Continuation

    init(continuation: AsyncStream<[String]>.Continuation) {
        self.continuation = continuation
    }

    func call(ignoredUserIds: [String]) { continuation.yield(ignoredUserIds) }
}
