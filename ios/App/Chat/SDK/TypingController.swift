import AtumChat
import AtumNativeAPI
import Foundation
import MatrixRustSDK

@MainActor
protocol TypingControlling: AnyObject {
    var participants: [TypingParticipant] { get }
    var onParticipantsChange: (@MainActor ([TypingParticipant]) -> Void)? { get set }
    func setShareActivity(_ sharing: Bool)
    func draftChanged(_ text: String)
    func messageSent()
    func close()
}

/// Lean SDK wrapper around `Room.subscribeToTypingNotifications` and `Room.typingNotice`.
@MainActor
final class TypingController: TypingControlling {
    private(set) var participants: [TypingParticipant] = []
    var onParticipantsChange: (@MainActor ([TypingParticipant]) -> Void)?

    private let room: Room
    private var observer: RoomTypingObserver?
    private var ignoredUsers: TypingIgnoredUsers?
    private var shareActivity: Bool
    private var notice: TypingNoticePolicy
    private var pauseTimer: Task<Void, Never>?
    private var armedPauseDeadline: TimeInterval?
    private var noticeTail: Task<Void, Never>?
    private var closed = false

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

    private func schedulePause() {
        guard let deadline = notice.pauseDeadline else { cancelPause(); return }
        let armed = armedPauseDeadline
        armedPauseDeadline = deadline
        if pauseTimer != nil, let armed, armed <= deadline { return }
        pauseTimer?.cancel()
        pauseTimer = Task { @MainActor [weak self] in
            while let wake = self?.armedPauseDeadline {
                try? await Task.sleep(for: .seconds(max(0, wake - Self.now)))
                guard !Task.isCancelled, let self, let deadline = self.armedPauseDeadline else { return }
                if deadline > Self.now { continue }
                self.pauseTimer = nil
                self.armedPauseDeadline = nil
                self.perform(self.notice.tick(now: Self.now))
                self.schedulePause()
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
        profileTasks.values.forEach { $0.cancel() }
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
                if let profile { self.profiles[id] = profile; self.publish() }
            }
        }
    }
}

private final class RoomTypingListener: TypingNotificationsListener, RoomMessageLikeEventsListener {
    enum Signal: Sendable { case typing([String]), message(String) }
    let continuation: AsyncStream<Signal>.Continuation
    init(continuation: AsyncStream<Signal>.Continuation) { self.continuation = continuation }
    func call(typingUserIds: [String]) { continuation.yield(.typing(typingUserIds)) }
    func onEvent(event: RoomMessageLikeEvent) { continuation.yield(.message(event.sender)) }
}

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

    deinit { task.cancel(); handle.cancel() }
}

private final class TypingIgnoredUsersListener: IgnoredUsersListener {
    let continuation: AsyncStream<[String]>.Continuation
    init(continuation: AsyncStream<[String]>.Continuation) { self.continuation = continuation }
    func call(ignoredUserIds: [String]) { continuation.yield(ignoredUserIds) }
}
