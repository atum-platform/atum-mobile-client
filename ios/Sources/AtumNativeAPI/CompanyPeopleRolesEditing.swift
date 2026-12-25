import Foundation

// REQ-CONTACT-MANAGEMENT-01 Slice 3B: the owner/admin editor for a member's
// descriptive Team Space details (job title and reporting line), as a pure
// value plus one `@MainActor` save that talks to `CompanyPeopleRolesStore`.
//
// Rules it holds:
// - A session exists only for an owner/admin viewer over a complete snapshot.
// - The typed draft is never sanitized in place and never discarded by a
//   failed save: every failure leaves the draft as the person wrote it.
// - The patch is the exact tri-state diff against the base the draft was
//   started from (`unchanged` omits, `clear` sends null, `set` sends a value).
// - A `409` keeps the draft and shows the server's latest values. "Keep my
//   changes" moves the base to the latest revision and keeps only the fields
//   the person changed, so a field they did not touch never overwrites
//   another device's edit; "Use latest" takes the server's values.
// - Membership role and channel lead are never part of the patch.

/// One line the editor or the directory shows: a validation stop, or the
/// answer to a read or save.
public enum CompanyPeopleRolesNotice: Error, Equatable, Hashable, Sendable {
    case titleTooLong
    case invalidCharacters
    case noChanges
    case selfReporting
    case invalidManager
    case memberNotFound
    case denied
    case conflictUpdated
    case rateLimited
    case unavailable
    case reauth
    case saveFailed

    public var copyKey: CompanyPeopleRolesCopyKey {
        switch self {
        case .titleTooLong: .errorTitleTooLong
        case .invalidCharacters: .errorInvalidCharacters
        case .noChanges: .errorNoChanges
        case .selfReporting: .errorSelfReporting
        case .invalidManager: .errorInvalidManager
        case .memberNotFound: .errorMemberNotFound
        case .denied: .errorDenied
        case .conflictUpdated: .errorConflictUpdated
        case .rateLimited: .errorRateLimited
        case .unavailable: .errorUnavailable
        case .reauth: .errorReauth
        case .saveFailed: .errorSaveFailed
        }
    }

    /// The editor field the line belongs under; nil for the sheet's banner.
    public var field: CompanyMemberDescriptionField? {
        switch self {
        case .titleTooLong, .invalidCharacters: .title
        case .selfReporting, .invalidManager: .reportsTo
        default: nil
        }
    }

    /// Informational (not drawn in the danger colour).
    public var isInformational: Bool { self == .conflictUpdated }

    /// The line for a failed directory read; nil when nothing should be said
    /// (a cancelled read, or "off", which falls back to the legacy list).
    public static func loadNotice(_ failure: CompanyPeopleRolesFailure) -> CompanyPeopleRolesNotice? {
        switch failure {
        case .unauthenticated: .reauth
        case .denied: .denied
        case .rateLimited: .rateLimited
        case .cancelled, .notFound, .unbound: nil
        case .invalid, .conflict, .tooLarge, .unavailable, .transportUnavailable, .invalidResponse: .unavailable
        }
    }

    /// The line for a failed save in the same account and company.
    /// `setManager` says whether the save named a new manager (a `400` then
    /// means that person can no longer be chosen). A save cut off by a client
    /// change or sign-in renewal in the same scope (`cancelled`, `unbound`)
    /// is "couldn't reach": the draft stays for a retry. (A save retired by an
    /// account or company change never reaches here.)
    public static func saveNotice(_ failure: CompanyPeopleRolesFailure,
                                  setManager: Bool) -> CompanyPeopleRolesNotice {
        switch failure {
        case .invalid: setManager ? .invalidManager : .saveFailed
        case .unauthenticated: .reauth
        case .denied: .denied
        case .notFound: .memberNotFound
        case .conflict: .conflictUpdated
        case .rateLimited: .rateLimited
        case .unavailable, .transportUnavailable, .cancelled, .unbound: .unavailable
        case .tooLarge, .invalidResponse: .saveFailed
        }
    }
}

/// The two answers to "updated on another device".
public enum CompanyMemberDescriptionConflictChoice: String, CaseIterable, Sendable {
    /// Rebase onto the latest revision keeping the fields the person changed, then save.
    case keepMyChanges
    /// Take the server's latest values.
    case useLatest

    public var copyKey: CompanyPeopleRolesCopyKey {
        switch self {
        case .keepMyChanges: .conflictKeepMyChangesAction
        case .useLatest: .conflictUseLatestAction
        }
    }
}

public enum CompanyMemberDescriptionField: String, CaseIterable, Sendable {
    case title
    case reportsTo
}

/// The exact patch Save sends.
public struct CompanyMemberDescriptionPlan: Equatable, Sendable {
    public let expectedRevision: Int
    public let title: CompanyMemberTitlePatch
    public let reportsTo: CompanyMemberReportsToPatch
}

/// An owner/admin editing one member's job title and reporting line.
public struct CompanyMemberDescriptionEditSession: Equatable, Sendable {
    public let companyID: NativeID
    public let memberRef: String
    /// The `descriptionRevision` the draft was started from (or rebased onto).
    public private(set) var baseRevision: Int
    public private(set) var initialTitle: String?
    public private(set) var initialReportsTo: String?

    /// The job title box as typed.
    public var draftTitle: String
    /// The chosen manager's `memberRef`; nil for none.
    public var draftReportsTo: String?

    /// The server's latest values after a `409`, shown beside the draft.
    public private(set) var conflict: CompanyMemberDescription?
    public var notice: CompanyPeopleRolesNotice?
    public internal(set) var isSaving = false

    /// Starts a session, or nil unless the viewer may edit (owner/admin over a
    /// complete snapshot) and the member is in that snapshot.
    public init?(companyID: NativeID, entry: CompanyPersonRoleEntry?,
                 viewerCanEditDescriptions: Bool, hasCompleteSnapshot: Bool) {
        guard viewerCanEditDescriptions, hasCompleteSnapshot, let entry else { return nil }
        self.companyID = companyID
        memberRef = entry.memberRef
        baseRevision = entry.descriptionRevision
        initialTitle = entry.title
        initialReportsTo = entry.reportsTo
        draftTitle = entry.title ?? ""
        draftReportsTo = entry.reportsTo
    }

    /// Starts a session from the store's current answer for `memberRef`.
    @available(macOS 14.0, *)
    @MainActor
    public init?(store: CompanyPeopleRolesStore, memberRef: String) {
        guard let companyID = store.activeCompanyID else { return nil }
        self.init(companyID: companyID, entry: store.person(memberRef: memberRef),
                  viewerCanEditDescriptions: store.viewerCanEditDescriptions,
                  hasCompleteSnapshot: store.hasCompleteSnapshot)
    }

    // MARK: Draft state

    /// Unicode scalars in the title as it would be saved (for the live count).
    public var titleScalarCount: Int {
        switch Self.sanitize(draftTitle) {
        case let .success(value): value?.unicodeScalars.count ?? 0
        case .failure: draftTitle.unicodeScalars.count
        }
    }

    /// Show the live count once the title is within 20 of the limit.
    public var showsTitleCount: Bool {
        titleScalarCount >= CompanyPeopleRolesContract.titleMaxCodePoints - 20
    }

    /// The draft differs from the base, with a blank or whitespace-only title
    /// meaning no title. An unsavable title counts as a change (Save then
    /// says why).
    public var hasChanges: Bool {
        if draftReportsTo != initialReportsTo { return true }
        switch Self.sanitize(draftTitle) {
        case let .success(value): return value != initialTitle
        case .failure: return true
        }
    }

    public var isInConflict: Bool { conflict != nil }

    /// Save is offered: something changed, nothing is in flight, and the
    /// viewer may still edit (a `403` save or a demotion turns it off while
    /// the draft stays on screen).
    public func canSave(viewerCanEditDescriptions: Bool, isSaving: Bool) -> Bool {
        viewerCanEditDescriptions && !isSaving && hasChanges
    }

    /// Applies the person's answer to a conflict. `keepMyChanges` only
    /// rebases; the caller then saves.
    public mutating func resolveConflict(_ choice: CompanyMemberDescriptionConflictChoice) {
        switch choice {
        case .keepMyChanges: keepMyChangesRebasingOnConflict()
        case .useLatest: useLatestServerValues()
        }
    }

    /// Chooses a manager (nil clears). Picking the member themself is refused.
    public mutating func chooseManager(_ memberRef: String?) {
        if let memberRef, memberRef == self.memberRef {
            notice = .selfReporting
            return
        }
        draftReportsTo = memberRef
        if notice?.field == .reportsTo { notice = nil }
    }

    public mutating func clearTitle() {
        draftTitle = ""
        if notice?.field == .title { notice = nil }
    }

    // MARK: Plan

    /// The patch for Save, or the first reason it cannot be sent.
    public func plan() -> Result<CompanyMemberDescriptionPlan, CompanyPeopleRolesNotice> {
        let title: String?
        switch Self.sanitize(draftTitle) {
        case let .success(value): title = value
        case let .failure(notice): return .failure(notice)
        }
        if let draftReportsTo {
            if draftReportsTo == memberRef { return .failure(.selfReporting) }
            guard CompanyPeopleRolesContract.isValidMemberRef(draftReportsTo) else {
                return .failure(.invalidManager)
            }
        }
        let titlePatch = Self.diff(title, initialTitle)
        let reportsToPatch = Self.diff(draftReportsTo, initialReportsTo)
        guard titlePatch.isPresent || reportsToPatch.isPresent else { return .failure(.noChanges) }
        return .success(CompanyMemberDescriptionPlan(expectedRevision: baseRevision,
                                                     title: titlePatch, reportsTo: reportsToPatch))
    }

    // MARK: Answers

    /// A save failed: keep the draft and say why. A `409` also holds the
    /// server's latest values for "Keep my changes" / "Use latest".
    public mutating func apply(failure: CompanyPeopleRolesFailure, setManager: Bool) {
        isSaving = false
        if case let .conflict(answer) = failure, answer.current.memberRef == memberRef {
            conflict = answer.current
        }
        notice = CompanyPeopleRolesNotice.saveNotice(failure, setManager: setManager)
    }

    /// Keep the person's changes over the latest version: the base becomes the
    /// server's latest revision; a field the person changed keeps their draft
    /// and a field they did not touch takes the latest value, so Save sends
    /// only what they changed.
    public mutating func keepMyChangesRebasingOnConflict() {
        guard let latest = conflict else { return }
        let titleChanged: Bool = switch Self.sanitize(draftTitle) {
        case let .success(value): value != initialTitle
        case .failure: true
        }
        let managerChanged = draftReportsTo != initialReportsTo
        baseRevision = latest.descriptionRevision
        initialTitle = latest.title
        initialReportsTo = latest.reportsTo
        if !titleChanged { draftTitle = latest.title ?? "" }
        if !managerChanged { draftReportsTo = latest.reportsTo }
        conflict = nil
        notice = nil
    }

    /// Drop the draft and take the server's latest values.
    public mutating func useLatestServerValues() {
        guard let latest = conflict else { return }
        baseRevision = latest.descriptionRevision
        initialTitle = latest.title
        initialReportsTo = latest.reportsTo
        draftTitle = latest.title ?? ""
        draftReportsTo = latest.reportsTo
        conflict = nil
        notice = nil
    }

    // MARK: Helpers

    static func sanitize(_ raw: String) -> Result<String?, CompanyPeopleRolesNotice> {
        do {
            return .success(try CompanyPeopleRolesText.sanitizeTitle(raw))
        } catch CompanyPeopleRolesTextError.tooLong {
            return .failure(.titleTooLong)
        } catch {
            return .failure(.invalidCharacters)
        }
    }

    static func diff(_ value: String?, _ base: String?) -> CompanyMemberDescriptionFieldPatch<String> {
        if value == base { return .unchanged }
        return .fromOptional(value)
    }
}

/// How one Save ended.
public enum CompanyMemberDescriptionSaveOutcome: Equatable, Sendable {
    /// Saved; the store holds the new description.
    case saved(CompanyMemberDescription)
    /// Not sent, refused or cut off in the same account and company: the
    /// session carries the notice and the draft; the editor stays open.
    case kept
    /// The account or company changed: close the editor, change nothing.
    case retired
}

public enum CompanyPeopleRolesEditing {
    /// Validates, sends the exact patch through the store and folds the answer
    /// into `session`. `isCurrent` (account scope and open company) is checked
    /// before sending and after the answer; a retired save never touches the
    /// session.
    @available(macOS 14.0, *)
    @MainActor
    public static func save(_ session: inout CompanyMemberDescriptionEditSession,
                            store: CompanyPeopleRolesStore,
                            isCurrent: @MainActor () -> Bool) async -> CompanyMemberDescriptionSaveOutcome {
        guard isCurrent(), store.activeCompanyID == session.companyID else { return .retired }
        guard !session.isSaving else { return .kept }
        // Rebase on a working copy when saving from a conflict so a same-scope
        // cancellation or transient failure never loses the server comparison
        // or the "Use latest" action.
        var attempt = session
        if attempt.isInConflict { attempt.keepMyChangesRebasingOnConflict() }
        let plan: CompanyMemberDescriptionPlan
        switch attempt.plan() {
        case let .success(value): plan = value
        case let .failure(notice):
            session.notice = notice
            return .kept
        }
        let setManager: Bool = if case .set = plan.reportsTo { true } else { false }
        session.isSaving = true
        session.notice = nil
        do {
            let saved = try await store.updateDescription(memberRef: attempt.memberRef,
                                                          expectedRevision: plan.expectedRevision,
                                                          title: plan.title, reportsTo: plan.reportsTo)
            guard isCurrent(), store.activeCompanyID == session.companyID else { return .retired }
            attempt.isSaving = false
            session = attempt
            return .saved(saved)
        } catch {
            // Only a real account or company change retires the editor. A
            // client swap or sign-in renewal in the same scope cancels the
            // request (`cancelled`, `unbound`): keep the draft, any conflict
            // comparison, and say so.
            guard isCurrent(), store.activeCompanyID == session.companyID else { return .retired }
            let failure = error as? CompanyPeopleRolesFailure ?? .transportUnavailable
            if case let .conflict(answer) = failure, answer.current.memberRef == attempt.memberRef {
                attempt.apply(failure: failure, setManager: setManager)
                session = attempt
            } else {
                session.apply(failure: failure, setManager: setManager)
            }
            return .kept
        }
    }
}
