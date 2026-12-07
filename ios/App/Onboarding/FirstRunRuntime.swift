import Foundation

/// Canonical v2 welcome state written to `io.atum.onboarding.first_run.v2`
/// (`apps/desktop/src/matrix/first-run-onboarding.ts`).
enum FirstRunWelcomeV2State: String, Equatable, Sendable {
    case open
    case done
    case dismissed
}

/// The account-wide first-run records shared with desktop
/// (`apps/desktop/src/matrix/first-run-onboarding.ts`).
///
/// Canonical `v2` (`io.atum.onboarding.first_run.v2`) owns the cross-device
/// welcome state (`open` | `done` | `dismissed`). Historical `v1`
/// (`io.atum.onboarding.first_run`) is read-only compatibility so existing
/// accounts never replay onboarding; iOS never writes `v1`.
enum FirstRunMarkerRecord {
    static let v2EventType = "io.atum.onboarding.first_run.v2"
    static let legacyV1EventType = "io.atum.onboarding.first_run"

    /// Parses canonical `v2` welcome state matching desktop `readWelcome`.
    /// Nil input means no `v2` record exists. Any present malformed,
    /// unreadable, or unknown future shape defaults to `.done` so welcome
    /// never replays.
    static func welcomeV2State(from v2Content: String?) -> FirstRunWelcomeV2State? {
        guard let v2Content else { return nil }
        guard let data = v2Content.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .done
        }
        // `client.accountData(eventType:)` may return bare content JSON or the
        // account-data event envelope; accept only a matching event envelope.
        let content: [String: Any]
        if root["type"] as? String == v2EventType,
           let wrapped = root["content"] as? [String: Any] {
            content = wrapped
        } else {
            content = root
        }
        guard isExactIntegerTwo(content["v"]),
              let rawState = content["state"] as? String,
              let parsed = FirstRunWelcomeV2State(rawValue: rawState) else {
            return .done
        }
        return parsed
    }

    /// Resolves effective onboarding state from canonical `v2` and read-only
    /// legacy `v1` account data. Any present legacy `v1` record always resolves
    /// `.answered` (even when `v2` is `"open"`), matching Desktop's separate
    /// `v1` suppression gate so a partial mixed-version write never replays
    /// onboarding. Otherwise, once `v2` is present, its state governs
    /// (`open` → `.unseen`; `done`, `dismissed`, or unreadable → `.answered`).
    static func state(v2Content: String?, legacyV1Content: String?) -> FirstRunMarkerState {
        if legacyV1Content != nil { return .answered }
        if let v2 = welcomeV2State(from: v2Content) {
            return v2 == .open ? .unseen : .answered
        }
        return .unseen
    }

    /// Canonical `v2` completion record written only to `v2EventType`.
    static func phoneCompletionAnswerJSON(nowMilliseconds: Int64) -> String? {
        guard nowMilliseconds >= 0 else { return nil }
        return #"{"v":2,"state":"done","at":\#(nowMilliseconds)}"#
    }

    private static func isExactIntegerTwo(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return false }
        let double = number.doubleValue
        return double.isFinite && double.rounded() == double && Int(exactly: double) == 2
    }
}

enum FirstRunMarkerFailure: Error, Equatable, Sendable {
    case stale
    case unavailable
    case failed
}

/// The pinned Rust SDK exposes only the synchronized state-store read for
/// global account data; its network `fetch_account_data` is not in the FFI.
/// `RoomListServiceState.settingUp` is the first-sync milestone (the state
/// machine documents it as "the first rooms have been synced"), so a missing
/// account-data record before that point is not authoritative. For cross-device
/// first-run state, sync must also be currently healthy (not offline/degraded)
/// so a stale cached `v2: open` record never replays an already-dismissed offer.
enum FirstRunMarkerReadiness {
    static func canRead(sessionReady: Bool, completedInitialSync: Bool,
                        syncHealthy: Bool = true) -> Bool {
        sessionReady && completedInitialSync && syncHealthy
    }
}

/// Owns one signed-in runtime's marker state. The owner reads both canonical
/// `v2` and read-only legacy `v1` account data, writes only canonical `v2`,
/// never overwrites a terminal record (`done`, `dismissed`, unreadable `v2`,
/// or any account with legacy `v1` present), never publishes a late result
/// after its account, device or runtime changed, and never turns an `answered`
/// record back into an offer after a read failure.
@MainActor
final class FirstRunMarkerCoordinator {
    struct Snapshot: Equatable, Sendable {
        let v2: String?
        let legacyV1: String?

        init(v2: String? = nil, legacyV1: String? = nil) {
            self.v2 = v2
            self.legacyV1 = legacyV1
        }
    }

    struct IO {
        let readV2: @MainActor () async throws -> String?
        let readLegacyV1: @MainActor () async throws -> String?
        let writeV2: @MainActor (String) async throws -> Void
        let isCurrent: @MainActor () -> Bool
        let nowMilliseconds: @MainActor () -> Int64

        init(readV2: @escaping @MainActor () async throws -> String?,
             readLegacyV1: @escaping @MainActor () async throws -> String?,
             writeV2: @escaping @MainActor (String) async throws -> Void,
             isCurrent: @escaping @MainActor () -> Bool,
             nowMilliseconds: @escaping @MainActor () -> Int64) {
            self.readV2 = readV2
            self.readLegacyV1 = readLegacyV1
            self.writeV2 = writeV2
            self.isCurrent = isCurrent
            self.nowMilliseconds = nowMilliseconds
        }
    }

    private(set) var state: FirstRunMarkerState = .unknown

    private let io: IO
    private var generation: UInt64 = 0
    private var inFlightAnswer: Task<Void, Error>?
    private var inFlightGeneration: UInt64?
    private var inFlightAnswerID: UInt64 = 0
    private var nextAnswerID: UInt64 = 0

    init(io: IO) {
        self.io = io
    }

    var isCurrent: Bool { io.isCurrent() }

    func reset() {
        generation &+= 1
        inFlightAnswer?.cancel()
        inFlightAnswer = nil
        inFlightGeneration = nil
        state = .unknown
    }

    func refresh() async {
        let expected = generation
        let snapshot: Snapshot
        do {
            snapshot = try await readSnapshot()
        } catch {
            guard generation == expected, io.isCurrent() else { return }
            // An answered account stays answered through an outage. An unseen
            // account becomes unknown rather than being offered again.
            if state != .answered { state = .unknown }
            return
        }
        guard generation == expected, io.isCurrent() else { return }
        let next = FirstRunMarkerRecord.state(v2Content: snapshot.v2,
                                              legacyV1Content: snapshot.legacyV1)
        guard !(state == .answered && next == .unseen) else { return }
        state = next
    }

    /// Records canonical `v2` completion (`state:"done"`) only when the
    /// synchronized account-data store is still unseen (`legacyV1` is absent
    /// and `v2` is `"open"` or absent). Terminal `v2` states and any account
    /// with legacy `v1` present latch `.answered` without writing.
    func answer() async throws {
        guard io.isCurrent() else { throw FirstRunMarkerFailure.stale }

        // The local latch: once this owner knows the account answered, do not
        // issue another GET or PUT.
        if state == .answered { return }

        let expected = generation
        if let inFlight = inFlightAnswer, inFlightGeneration == expected {
            try await inFlight.value
            return
        }

        nextAnswerID &+= 1
        let answerID = nextAnswerID
        let task = Task { @MainActor [weak self] in
            guard let self else { throw FirstRunMarkerFailure.stale }
            defer {
                if self.inFlightAnswerID == answerID {
                    self.inFlightAnswer = nil
                    self.inFlightGeneration = nil
                }
            }
            try await self.performAnswer(expected: expected)
        }
        inFlightAnswer = task
        inFlightGeneration = expected
        inFlightAnswerID = answerID
        try await task.value
    }

    private func readSnapshot() async throws -> Snapshot {
        let v2 = try await io.readV2()
        let legacyV1 = try await io.readLegacyV1()
        return Snapshot(v2: v2, legacyV1: legacyV1)
    }

    private func performAnswer(expected: UInt64) async throws {
        guard generation == expected, io.isCurrent() else { throw FirstRunMarkerFailure.stale }
        if state == .answered { return }

        let snapshot: Snapshot
        do {
            snapshot = try await readSnapshot()
        } catch {
            guard generation == expected, io.isCurrent() else { throw FirstRunMarkerFailure.stale }
            if state != .answered { state = .unknown }
            throw FirstRunMarkerFailure.failed
        }
        guard generation == expected, io.isCurrent() else { throw FirstRunMarkerFailure.stale }

        if snapshot.legacyV1 != nil
            || FirstRunMarkerRecord.state(v2Content: snapshot.v2,
                                          legacyV1Content: snapshot.legacyV1) == .answered {
            state = .answered
            return
        }

        // A refresh or another local read may have learned about an answer
        // while this task was suspended. Never write over that local truth.
        if state == .answered { return }

        guard let payload = FirstRunMarkerRecord.phoneCompletionAnswerJSON(
            nowMilliseconds: io.nowMilliseconds()
        ) else {
            throw FirstRunMarkerFailure.unavailable
        }

        do {
            try await io.writeV2(payload)
        } catch {
            guard generation == expected, io.isCurrent() else { throw FirstRunMarkerFailure.stale }
            throw FirstRunMarkerFailure.failed
        }
        guard generation == expected, io.isCurrent() else { throw FirstRunMarkerFailure.stale }
        state = .answered
    }
}
