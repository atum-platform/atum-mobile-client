import Foundation
import Observation

/// Typed failures surfaced by `PersonalContactsStore`.
/// Never carries raw server bodies or credentials.
public enum PersonalContactsFailure: Error, Equatable, Sendable {
    case invalid
    case unauthenticated
    case denied
    case notFound
    case subjectUnavailable
    case conflict(PersonalContactsConflict)
    case limitReached(PersonalContactsLimitReached)
    case tooLarge
    case rateLimited(retryAfterSeconds: Int?)
    case unavailable
    case transportUnavailable
    case invalidResponse
    case cancelled
    case unbound

    init(_ error: any Error) {
        if let failure = error as? PersonalContactsFailure {
            self = failure
            return
        }
        if let wire = error as? PersonalContactsWireError {
            switch wire {
            case .invalid: self = .invalid
            case .unauthenticated: self = .unauthenticated
            case .denied: self = .denied
            case .notFound: self = .notFound
            case .subjectUnavailable: self = .subjectUnavailable
            case let .conflict(conflict): self = .conflict(conflict)
            case let .limitReached(limitReached): self = .limitReached(limitReached)
            case .tooLarge: self = .tooLarge
            case let .rateLimited(retryAfterSeconds): self = .rateLimited(retryAfterSeconds: retryAfterSeconds)
            case .unavailable: self = .unavailable
            }
            return
        }
        if let clientError = error as? NativeDomainClientFailure {
            switch clientError {
            case .invalidRequest: self = .invalid
            case .invalidResponse, .responseTooLarge, .redirectRefused: self = .invalidResponse
            case .transportUnavailable: self = .transportUnavailable
            case .cancelled: self = .cancelled
            case .authenticationRefused: self = .unauthenticated
            case .http, .assistantName: self = .invalidResponse
            }
            return
        }
        if error is CancellationError {
            self = .cancelled
            return
        }
        if error is ContractViolation || error is PersonalContactTextError {
            self = .invalid
            return
        }
        self = .transportUnavailable
    }

    /// The Contacts service itself answered (the feature is on): any typed
    /// refusal other than `404 not_found`. A transport error, a cancelled
    /// request, a client-side refusal or an unreadable body proves nothing.
    public var provesAvailability: Bool {
        switch self {
        case .unauthenticated, .denied, .subjectUnavailable, .conflict, .limitReached, .tooLarge,
             .rateLimited, .unavailable:
            return true
        case .invalid, .notFound, .transportUnavailable, .invalidResponse, .cancelled, .unbound:
            return false
        }
    }
}

/// Account-scoped authoritative store for `atum.contacts/1` personal contacts.
///
/// Key invariants:
/// - Fenced by `owner` + monotonic `generation`: sign-out or `A -> nil -> A`
///   immediately wipes cached state and discards any late in-flight responses.
/// - Error-as-empty prohibition: read failures (`503` / transport errors) never
///   blank loaded contacts; instead the last authoritative snapshot is preserved
///   with `isStale = true` and `lastError` set.
/// - Feature-disabled `404 not_found` enters `.unavailable` cleanly without
///   fabricating an empty book or surfacing an error banner.
/// - Canonical indexing is exclusively by `contactId` and `subject.matrixUser.rawValue`
///   (never display name or `@handle`).
/// - Local state is replaced only from authoritative `200`/`201` responses or
///   `409 conflict` (`bookRevision` + `current`).
@available(macOS 14.0, *)
@MainActor @Observable public final class PersonalContactsStore {
    public enum State: Equatable, Sendable {
        case idle
        case loading
        case loaded(bookRevision: Int, contacts: [PersonalContact])
        case unavailable
        case failed(PersonalContactsFailure)
    }

    @ObservationIgnored public var onChange: (@MainActor (State) -> Void)?

    public private(set) var owner: String?
    public private(set) var state: State = .idle
    public private(set) var bookRevision: Int?
    public private(set) var contacts: [PersonalContact] = []
    public private(set) var hasCompleteSnapshot: Bool = false
    public private(set) var isStale: Bool = false
    public private(set) var lastError: PersonalContactsFailure?
    /// The Contacts service has answered this account with something other
    /// than `404 not_found` (a success, a conflict, `401`/`403`, `429`,
    /// `503 unavailable`, …). Never set by a transport error. Cleared by
    /// `bind`, `signOut` and a `404` (feature off). Entry points stay hidden
    /// until it is true, so an offline first launch fails closed.
    public private(set) var hasConfirmedAvailability: Bool = false

    @ObservationIgnored private var api: (any PersonalContactsAPI)?
    @ObservationIgnored private var generation: UInt64 = 0
    private var contactsByID: [NativeID: PersonalContact] = [:]
    private var contactIDBySubject: [String: NativeID] = [:]
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    public init() {}

    /// Canonical lookup by server-allocated `contactId`.
    public func contact(id: NativeID) -> PersonalContact? {
        contactsByID[id]
    }

    /// Canonical lookup by permanent Matrix user ID (`subject.matrixUser.rawValue`).
    public func contact(forSubject matrixUser: String) -> PersonalContact? {
        contactIDBySubject[matrixUser].flatMap { contactsByID[$0] }
    }

    /// Canonical lookup by typed `NativeMatrixUser`.
    public func contact(forSubject matrixUser: NativeMatrixUser) -> PersonalContact? {
        contact(forSubject: matrixUser.rawValue)
    }

    /// Bind before loading or mutating contacts for an account.
    /// Signing out (`owner == nil`) or switching accounts wipes all cached state
    /// and advances `generation` so `A -> signed out -> A` fences prior in-flight work.
    public func bind(owner: String?) {
        guard self.owner != owner else { return }
        generation &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        api = nil
        self.owner = owner
        clearCache(nextState: .idle, error: nil)
    }

    /// Convenience to bind an account and attach its API client in one call.
    public func bind(owner: String?, api: (any PersonalContactsAPI)?) {
        if self.owner != owner {
            bind(owner: owner)
        }
        if owner != nil {
            setAPI(api)
        }
    }

    /// Replace the API transport (e.g. on bearer client replacement for the same owner).
    /// Retires any in-flight refresh while retaining the current owner's cached contacts.
    public func setAPI(_ api: (any PersonalContactsAPI)?) {
        generation &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        self.api = owner == nil ? nil : api
        if state == .loading {
            isStale = bookRevision != nil
            setState(.idle)
        }
    }

    /// Explicit sign-out: wipes state and fences all prior requests.
    public func signOut() {
        bind(owner: nil)
    }

    /// Refreshes the personal contact book from `GET /api/matrix/v1/contacts`.
    /// Never blanks previously loaded contacts on transient errors.
    public func refresh() async {
        guard owner != nil, let currentAPI = api else { return }
        if let existingTask = refreshTask {
            await existingTask.value
            return
        }
        let epoch = generation
        if !hasCompleteSnapshot {
            isStale = false
            lastError = nil
            setState(.loading)
        }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.generation == epoch {
                    self.refreshTask = nil
                }
            }
            do {
                let response = try await currentAPI.listPersonalContacts()
                guard self.generation == epoch, !Task.isCancelled else { return }
                // Any `200` list is the service answering: the feature is on.
                self.hasConfirmedAvailability = true
                // Never rewind past a newer authoritative revision adopted while this read was in flight.
                if let existingRevision = self.bookRevision, response.bookRevision < existingRevision {
                    if !self.hasCompleteSnapshot {
                        let retry = try await currentAPI.listPersonalContacts()
                        guard self.generation == epoch, !Task.isCancelled else { return }
                        if let currentRevision = self.bookRevision, retry.bookRevision < currentRevision {
                            self.isStale = true
                            self.lastError = .unavailable
                            self.setState(.failed(.unavailable))
                            return
                        }
                        self.adoptList(retry)
                    }
                    return
                }
                self.adoptList(response)
            } catch {
                guard self.generation == epoch, !Task.isCancelled else { return }
                let failure = PersonalContactsFailure(error)
                self.noteAnswer(from: error, failure: failure)
                if failure == .notFound {
                    self.clearCache(nextState: .unavailable, error: nil)
                } else if self.hasCompleteSnapshot, let existingRevision = self.bookRevision {
                    self.isStale = true
                    self.lastError = failure
                    self.setState(.loaded(bookRevision: existingRevision, contacts: self.contacts))
                } else {
                    self.contacts = []
                    self.hasCompleteSnapshot = false
                    self.isStale = self.bookRevision != nil
                    self.lastError = failure
                    self.setState(.failed(failure))
                }
            }
        }
        refreshTask = task
        await task.value
    }

    /// Reads one contact from `GET /api/matrix/v1/contacts/{contactId}` and adopts
    /// its authoritative state.
    @discardableResult
    public func read(contactId: NativeID) async throws -> PersonalContact {
        guard owner != nil, let currentAPI = api else { throw PersonalContactsFailure.unbound }
        let epoch = generation
        do {
            let response = try await currentAPI.readPersonalContact(contactId: contactId)
            guard generation == epoch, !Task.isCancelled else { throw PersonalContactsFailure.cancelled }
            adoptSingleContact(response.contact, bookRevision: response.bookRevision, expectedDelta: 0)
            return response.contact
        } catch {
            guard generation == epoch, !Task.isCancelled else { throw PersonalContactsFailure.cancelled }
            let failure = PersonalContactsFailure(error)
            noteAnswer(from: error, failure: failure)
            if failure == .notFound, bookRevision != nil {
                isStale = true
            }
            lastError = failure
            throw failure
        }
    }

    /// Saves a new personal contact via `POST /api/matrix/v1/contacts`.
    /// Adopts authoritative `201` contact + `bookRevision`, or `409 conflict`
    /// (`bookRevision` + `current` replacement / subject eviction when `scope == .book && current == nil`).
    @discardableResult
    public func save(subjectMatrixUser: NativeMatrixUser,
                     alias: String? = nil,
                     relationship: String? = nil,
                     note: String? = nil,
                     expectedBookRevision: Int? = nil) async throws -> PersonalContact {
        guard owner != nil, let currentAPI = api else { throw PersonalContactsFailure.unbound }
        guard let expectedRev = expectedBookRevision ?? bookRevision else {
            throw PersonalContactsFailure.invalid
        }
        let request: PersonalContactSaveRequest
        do {
            request = try PersonalContactSaveRequest(expectedBookRevision: expectedRev,
                                                     subjectMatrixUser: subjectMatrixUser,
                                                     alias: alias,
                                                     relationship: relationship,
                                                     note: note)
        } catch {
            throw PersonalContactsFailure.invalid
        }
        let epoch = generation
        do {
            let response = try await currentAPI.savePersonalContact(request)
            guard generation == epoch, !Task.isCancelled else { throw PersonalContactsFailure.cancelled }
            adoptSingleContact(response.contact, bookRevision: response.bookRevision, expectedDelta: 1)
            return response.contact
        } catch {
            guard generation == epoch, !Task.isCancelled else { throw PersonalContactsFailure.cancelled }
            let failure = PersonalContactsFailure(error)
            noteAnswer(from: error, failure: failure)
            switch failure {
            case let .conflict(conflict):
                applyConflict(conflict, subjectMatrixUser: subjectMatrixUser.rawValue, contactId: nil)
                lastError = failure
            case let .limitReached(limitReached):
                adoptBookRevisionOnly(limitReached.bookRevision)
                lastError = failure
            case .notFound:
                // Collection POST 404 not_found means the contacts feature is OFF.
                clearCache(nextState: .unavailable, error: nil)
            default:
                lastError = failure
            }
            throw failure
        }
    }

    /// Updates an existing personal contact via `PATCH /api/matrix/v1/contacts/{contactId}`.
    /// Adopts authoritative `200` contact + `bookRevision`, or `409 conflict`.
    @discardableResult
    public func update(contactId: NativeID,
                       expectedRevision: Int? = nil,
                       alias: PersonalContactFieldPatch = .unchanged,
                       relationship: PersonalContactFieldPatch = .unchanged,
                       note: PersonalContactFieldPatch = .unchanged) async throws -> PersonalContact {
        guard owner != nil, let currentAPI = api else { throw PersonalContactsFailure.unbound }
        guard let revision = expectedRevision ?? contactsByID[contactId]?.revision else {
            throw PersonalContactsFailure.invalid
        }
        let request: PersonalContactUpdateRequest
        do {
            request = try PersonalContactUpdateRequest(expectedRevision: revision,
                                                       alias: alias,
                                                       relationship: relationship,
                                                       note: note)
        } catch {
            throw PersonalContactsFailure.invalid
        }
        let epoch = generation
        do {
            let response = try await currentAPI.updatePersonalContact(contactId: contactId, request)
            guard generation == epoch, !Task.isCancelled else { throw PersonalContactsFailure.cancelled }
            adoptSingleContact(response.contact, bookRevision: response.bookRevision, expectedDelta: 1)
            return response.contact
        } catch {
            guard generation == epoch, !Task.isCancelled else { throw PersonalContactsFailure.cancelled }
            let failure = PersonalContactsFailure(error)
            noteAnswer(from: error, failure: failure)
            switch failure {
            case let .conflict(conflict):
                applyConflict(conflict, subjectMatrixUser: nil, contactId: contactId)
                lastError = failure
            case .notFound:
                if bookRevision != nil { isStale = true }
                lastError = failure
            default:
                lastError = failure
            }
            throw failure
        }
    }

    /// Hard-deletes a personal contact via `DELETE /api/matrix/v1/contacts/{contactId}`.
    /// Immediately evicts the contact on authoritative `200`, or adopts `409 conflict`.
    @discardableResult
    public func remove(contactId: NativeID,
                       expectedRevision: Int? = nil) async throws -> PersonalContactRemoveResponse {
        guard owner != nil, let currentAPI = api else { throw PersonalContactsFailure.unbound }
        guard let revision = expectedRevision ?? contactsByID[contactId]?.revision else {
            throw PersonalContactsFailure.invalid
        }
        let request: PersonalContactRemoveRequest
        do {
            request = try PersonalContactRemoveRequest(expectedRevision: revision)
        } catch {
            throw PersonalContactsFailure.invalid
        }
        let epoch = generation
        do {
            let response = try await currentAPI.removePersonalContact(contactId: contactId, request)
            guard generation == epoch, !Task.isCancelled else { throw PersonalContactsFailure.cancelled }
            adoptRemoval(contactId: response.contactId, bookRevision: response.bookRevision)
            return response
        } catch {
            guard generation == epoch, !Task.isCancelled else { throw PersonalContactsFailure.cancelled }
            let failure = PersonalContactsFailure(error)
            noteAnswer(from: error, failure: failure)
            switch failure {
            case let .conflict(conflict):
                applyConflict(conflict, subjectMatrixUser: nil, contactId: contactId)
                lastError = failure
            case .notFound:
                if bookRevision != nil { isStale = true }
                lastError = failure
            default:
                lastError = failure
            }
            throw failure
        }
    }

    // MARK: - Authoritative State Adoption

    private func adoptList(_ response: PersonalContactsListResponse) {
        hasConfirmedAvailability = true
        contacts = response.contacts
        rebuildIndices()
        bookRevision = response.bookRevision
        hasCompleteSnapshot = true
        isStale = false
        lastError = nil
        setState(.loaded(bookRevision: response.bookRevision, contacts: contacts))
    }

    /// Adopts a single-contact authoritative response (item read, save, or update) while
    /// preserving monotonic `bookRevision` ordering and snapshot completeness:
    /// - Responses strictly older than our current `bookRevision` (or older than our cached
    ///   per-contact `revision`) are discarded so late responses can never resurrect deleted
    ///   contacts or rewind the book.
    /// - A single-contact response never fabricates a complete `.loaded` snapshot when
    ///   `hasCompleteSnapshot == false`, and marks the book stale whenever a revision gap
    ///   indicates intervening changes (`nextBookRevision != previous + expectedDelta`).
    private func adoptSingleContact(_ contact: PersonalContact,
                                    bookRevision nextBookRevision: Int,
                                    expectedDelta: Int,
                                    forceStale: Bool = false) {
        hasConfirmedAvailability = true
        if let existingRevision = bookRevision {
            if nextBookRevision < existingRevision {
                return
            }
            if expectedDelta > 0, nextBookRevision == existingRevision, hasCompleteSnapshot, !isStale {
                return
            }
        }
        if let existingContact = contactsByID[contact.contactId], contact.revision < existingContact.revision {
            return
        }
        let contiguous = !forceStale && hasCompleteSnapshot && !isStale
            && bookRevision.map { nextBookRevision == $0 + expectedDelta } == true
        let nextStale = !contiguous

        let subjectKey = contact.subject.matrixUser.rawValue
        // If the same subject previously existed under a different contactId (hard-delete + re-save), evict it.
        if let existingForSubject = contactIDBySubject[subjectKey], existingForSubject != contact.contactId {
            evict(contactId: existingForSubject)
        }
        if hasCompleteSnapshot {
            if let index = contacts.firstIndex(where: { $0.contactId == contact.contactId }) {
                let previousSubject = contacts[index].subject.matrixUser.rawValue
                if previousSubject != subjectKey {
                    contactIDBySubject.removeValue(forKey: previousSubject)
                }
                contacts[index] = contact
            } else {
                contacts.append(contact)
            }
        } else if let previous = contactsByID[contact.contactId] {
            let previousSubject = previous.subject.matrixUser.rawValue
            if previousSubject != subjectKey {
                contactIDBySubject.removeValue(forKey: previousSubject)
            }
        }
        contactsByID[contact.contactId] = contact
        contactIDBySubject[subjectKey] = contact.contactId
        bookRevision = nextBookRevision
        isStale = nextStale
        if !forceStale { lastError = nil }
        if hasCompleteSnapshot {
            setState(.loaded(bookRevision: nextBookRevision, contacts: contacts))
        }
    }

    private func adoptRemoval(contactId: NativeID, bookRevision nextBookRevision: Int) {
        hasConfirmedAvailability = true
        if let existingRevision = bookRevision {
            if nextBookRevision < existingRevision {
                return
            }
            if nextBookRevision == existingRevision, hasCompleteSnapshot, !isStale {
                return
            }
        }
        let contiguous = hasCompleteSnapshot && !isStale
            && bookRevision.map { nextBookRevision == $0 + 1 } == true
        evict(contactId: contactId)
        bookRevision = nextBookRevision
        isStale = !contiguous
        lastError = nil
        if hasCompleteSnapshot {
            setState(.loaded(bookRevision: nextBookRevision, contacts: contacts))
        }
    }

    private func evict(contactId: NativeID) {
        if let removed = contactsByID.removeValue(forKey: contactId) {
            if contactIDBySubject[removed.subject.matrixUser.rawValue] == contactId {
                contactIDBySubject.removeValue(forKey: removed.subject.matrixUser.rawValue)
            }
        }
        contacts.removeAll { $0.contactId == contactId }
    }

    private func evict(subjectMatrixUser: String) {
        if let id = contactIDBySubject.removeValue(forKey: subjectMatrixUser) {
            contactsByID.removeValue(forKey: id)
            contacts.removeAll { $0.contactId == id }
        }
    }

    private func applyConflict(_ conflict: PersonalContactsConflict,
                               subjectMatrixUser: String?,
                               contactId: NativeID?) {
        if let existingRevision = bookRevision, conflict.bookRevision < existingRevision {
            return
        }
        if let current = conflict.current {
            let expectedDelta: Int
            if conflict.scope == .contact,
               let prevContactRev = contactsByID[current.contactId]?.revision,
               current.revision >= prevContactRev {
                expectedDelta = current.revision - prevContactRev
            } else {
                expectedDelta = 0
            }
            adoptSingleContact(current,
                               bookRevision: conflict.bookRevision,
                               expectedDelta: expectedDelta,
                               forceStale: conflict.scope == .book)
        } else if conflict.scope == .book {
            if let subjectMatrixUser {
                evict(subjectMatrixUser: subjectMatrixUser)
            }
            if let contactId {
                evict(contactId: contactId)
            }
            bookRevision = conflict.bookRevision
            isStale = true
            if hasCompleteSnapshot {
                setState(.loaded(bookRevision: conflict.bookRevision, contacts: contacts))
            }
        }
    }

    private func adoptBookRevisionOnly(_ nextBookRevision: Int) {
        if let existingRevision = bookRevision, nextBookRevision < existingRevision {
            return
        }
        let unchanged = hasCompleteSnapshot && !isStale && bookRevision == nextBookRevision
        bookRevision = nextBookRevision
        isStale = !unchanged
        if hasCompleteSnapshot {
            setState(.loaded(bookRevision: nextBookRevision, contacts: contacts))
        }
    }

    private func rebuildIndices() {
        contactsByID.removeAll(keepingCapacity: true)
        contactIDBySubject.removeAll(keepingCapacity: true)
        for contact in contacts {
            contactsByID[contact.contactId] = contact
            contactIDBySubject[contact.subject.matrixUser.rawValue] = contact.contactId
        }
    }

    private func clearCache(nextState: State, error: PersonalContactsFailure?) {
        // Sign-in, sign-out and `404 not_found` all start over unconfirmed.
        hasConfirmedAvailability = false
        contacts = []
        contactsByID = [:]
        contactIDBySubject = [:]
        bookRevision = nil
        hasCompleteSnapshot = false
        isStale = false
        lastError = error
        setState(nextState)
    }

    /// Records that a failed request still came from the Contacts service itself.
    /// Transport-level failures (such as `NativeDomainClientFailure.authenticationRefused`
    /// from a rejected URLSession challenge) never prove availability.
    private func noteAnswer(from error: any Error, failure: PersonalContactsFailure) {
        guard !(error is NativeDomainClientFailure), failure.provesAvailability else { return }
        hasConfirmedAvailability = true
    }

    private func setState(_ nextState: State) {
        state = nextState
        onChange?(nextState)
    }
}
