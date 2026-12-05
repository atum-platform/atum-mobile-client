import Foundation
import Observation

/// Settings › Account › Privacy › Ignored people, as read from the homeserver.
/// Matches `AccountDeviceLoad` (`AccountDevices.swift`) so a read failure
/// (`nil`) is explicitly `.failed` and never collapses into `.loaded([])`.
enum IgnoredPeopleLoad: Equatable, Sendable {
    case loading
    case failed
    case loaded([IgnoredPerson])
}

/// Pure, testable value-type state for `IgnoredPeopleList`: distinguishes a
/// failed read from a confirmed-empty list, and tracks unignore failure without
/// dropping the row when `setIgnored(..., false)` returns `false`.
struct IgnoredPeopleState: Equatable, Sendable {
    var loadState: IgnoredPeopleLoad = .loading
    var workingUserID: String? = nil
    var unignoreFailed = false

    /// Begins a load or retry, clearing any stale unignore error.
    mutating func beginLoad() {
        loadState = .loading
        unignoreFailed = false
    }

    /// Applies the result of `actions.ignoredPeople?()`: `nil` (read failure
    /// or unavailable action) transitions to `.failed`; a non-nil list
    /// (including `[]`) transitions to `.loaded(people)`.
    mutating func finishLoad(_ people: [IgnoredPerson]?) {
        if let people {
            loadState = .loaded(people)
        } else {
            loadState = .failed
        }
    }

    /// Starts an unignore mutation if no other unignore is already in flight.
    @discardableResult
    mutating func beginUnignore(_ person: IgnoredPerson) -> Bool {
        guard workingUserID == nil else { return false }
        workingUserID = person.userID
        return true
    }

    /// Completes an unignore mutation:
    /// - `succeeded == false`: preserves the loaded list and sets
    ///   `unignoreFailed = true`.
    /// - `succeeded == true`: removes `person` from the loaded list and clears
    ///   `unignoreFailed = false`.
    mutating func finishUnignore(_ person: IgnoredPerson, succeeded: Bool) {
        if workingUserID == person.userID {
            workingUserID = nil
        }
        guard succeeded else {
            unignoreFailed = true
            return
        }
        if case var .loaded(people) = loadState {
            people.removeAll { $0.userID == person.userID }
            loadState = .loaded(people)
        }
        unignoreFailed = false
    }
}

/// Async controller for `IgnoredPeopleList` that drives `IgnoredPeopleState`
/// with generation-fenced reloads and single-flight unignore mutations.
@MainActor
@Observable
final class IgnoredPeopleController {
    private(set) var state = IgnoredPeopleState()
    @ObservationIgnored private var loadGeneration: UInt64 = 0

    var loadState: IgnoredPeopleLoad { state.loadState }
    var workingUserID: String? { state.workingUserID }
    var unignoreFailed: Bool { state.unignoreFailed }

    /// Loads or reloads the ignored-people list. A `nil` reader or `nil`
    /// return transitions to `.failed` (never `.loaded([])`).
    func load(using reader: (() async -> [IgnoredPerson]?)?) async {
        loadGeneration &+= 1
        let generation = loadGeneration
        state.beginLoad()
        guard let reader else {
            state.finishLoad(nil)
            return
        }
        let people = await reader()
        guard loadGeneration == generation, !Task.isCancelled else { return }
        state.finishLoad(people)
    }

    /// Attempts to unignore `person`. Returns `true` only when `setIgnored`
    /// succeeds; on `false` (or `nil` writer) keeps the loaded list intact and
    /// sets `unignoreFailed = true`.
    @discardableResult
    func unignore(
        _ person: IgnoredPerson,
        using setIgnored: ((String, Bool) async -> Bool)?
    ) async -> Bool {
        guard state.beginUnignore(person) else { return false }
        let succeeded: Bool
        if let setIgnored {
            succeeded = await setIgnored(person.userID, false)
        } else {
            succeeded = false
        }
        state.finishUnignore(person, succeeded: succeeded)
        return succeeded
    }
}
