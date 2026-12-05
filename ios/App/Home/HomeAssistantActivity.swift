import AtumChat
import Foundation
import MatrixRustSDK
import Observation

/// Live-only typing for the joined rooms selected by `RosterTyping`.
@MainActor
@Observable
final class HomeAssistantActivity {
    private(set) var typingByRoom: [String: RosterTypingState] = [:]

    @ObservationIgnored private var scope: HomeAssistantActivityKey.Scope?
    @ObservationIgnored private var watched: [String: Watch] = [:]
    @ObservationIgnored private var ignoredUsers: TypingIgnoredUsers?
    @ObservationIgnored private var ignoredUserIDs: Set<String>?

    private struct Watch {
        let kind: RoomKind
        let observer: RoomTypingObserver
    }

    func typing(for matrix: LiveMatrixSession?) -> [String: RosterTypingState] {
        let snapshot = typingByRoom
        guard let matrix, matrix.isReady, scope == .init(matrix) else { return [:] }
        return snapshot
    }

    func watch(_ key: HomeAssistantActivityKey, session matrix: LiveMatrixSession?) {
        guard key.scope == matrix.map({ .init($0) }) else { return }
        if key.scope != scope {
            stopAll()
            scope = key.scope
        }
        guard let matrix, matrix.isReady, key.ready,
              let scope, (try? matrix.runtime.requireCurrent()) != nil else {
            stopAll()
            return
        }

        for (id, watch) in watched where key.rooms[id] != watch.kind {
            watched.removeValue(forKey: id)
            typingByRoom.removeValue(forKey: id)
        }
        if ignoredUsers == nil, !key.rooms.isEmpty {
            ignoredUsers = TypingIgnoredUsers(client: matrix.runtime.client) { [weak self, weak matrix] ids in
                guard let self, let matrix, self.scope == scope, scope == .init(matrix) else { return }
                self.ignoredUserIDs = ids
                for watch in self.watched.values { watch.observer.updateIgnored(ids) }
            }
        }
        for (id, kind) in key.rooms {
            if let watch = watched[id] {
                watch.observer.updateLabels(knownNames: key.knownNames, agentUserIDs: [])
                continue
            }
            guard let room = try? matrix.room(id: id), room.membership() == .joined else { continue }
            let observer = RoomTypingObserver(room: room, kind: kind, resolvesProfiles: kind == .group,
                                              knownNames: key.knownNames) { [weak self, weak matrix] participants in
                guard let self, let matrix, self.scope == scope, scope == .init(matrix) else { return }
                let state = RosterTypingState(kind: kind, participants: participants)
                if self.typingByRoom[id] != state { self.typingByRoom[id] = state }
            }
            watched[id] = Watch(kind: kind, observer: observer)
            observer.updateIgnored(ignoredUserIDs)
        }
    }

    func stopAll() {
        scope = nil
        watched.removeAll()
        typingByRoom.removeAll()
        ignoredUsers = nil
        ignoredUserIDs = nil
    }
}

struct HomeAssistantActivityKey: Hashable {
    struct Scope: Hashable {
        let session: ObjectIdentifier
        let epoch: UInt64

        @MainActor init(_ matrix: LiveMatrixSession) {
            session = ObjectIdentifier(matrix)
            epoch = matrix.sessionEpoch
        }
    }

    let scope: Scope?
    let ready: Bool
    let rooms: [String: RoomKind]
    let knownNames: [String: String]
}
