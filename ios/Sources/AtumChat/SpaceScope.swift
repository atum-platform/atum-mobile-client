import Foundation

/// The active space the shell is showing (redesign plan A8, RD-5).
///
/// Pure value with deterministic persistence encoding/decoding, `RedesignSpace`
/// projection, and fail-closed reconciliation against confirmed active company
/// memberships.
public enum SpaceScope: Hashable, Sendable, Codable {
    case personal
    case company(id: String)

    /// The company ID when scoped to a company; `nil` in personal space.
    public var companyID: String? {
        switch self {
        case .personal: nil
        case let .company(id): id
        }
    }

    public var isPersonal: Bool { self == .personal }
    public var isCompany: Bool { companyID != nil }

    /// The space bucket passed to `RedesignGate.availability(_:space:)`.
    public var redesignSpace: RedesignSpace {
        switch self {
        case .personal: .personal
        case .company: .company
        }
    }

    /// Validates that a company identifier is non-empty, has no leading or
    /// trailing whitespace/newlines, and contains no control characters.
    public static func isValidCompanyID(_ id: String) -> Bool {
        guard !id.isEmpty else { return false }
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, id == trimmed else { return false }
        return !id.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    }

    /// Reconciles this scope against the account's confirmed active company
    /// memberships (RD-5). If `.company(id)` is malformed or no longer a
    /// confirmed active membership, returns `.personal` immediately.
    public func reconciled(confirmedCompanyIDs: Set<String>) -> SpaceScope {
        switch self {
        case .personal:
            return .personal
        case let .company(id):
            guard Self.isValidCompanyID(id), confirmedCompanyIDs.contains(id) else { return .personal }
            return self
        }
    }

    /// Deterministic string encoding for flat key-value persistence.
    public var storageValue: String {
        switch self {
        case .personal: "personal"
        case let .company(id): "company:" + id
        }
    }

    /// Decodes a `storageValue`; malformed, empty, whitespace-padded, or
    /// control-character company IDs fail closed (`nil`).
    public init?(storageValue: String) {
        if storageValue == "personal" {
            self = .personal
            return
        }
        let prefix = "company:"
        guard storageValue.hasPrefix(prefix) else { return nil }
        let id = String(storageValue.dropFirst(prefix.count))
        guard Self.isValidCompanyID(id) else { return nil }
        self = .company(id: id)
    }

    /// Decodes a persisted `storageValue`, failing closed to `.personal` on
    /// nil, empty, or malformed values.
    public static func decodeOrPersonal(storageValue: String?) -> SpaceScope {
        guard let storageValue, let decoded = SpaceScope(storageValue: storageValue) else {
            return .personal
        }
        return decoded
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case id
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        switch kind {
        case "personal":
            if let extra = try container.decodeIfPresent(String.self, forKey: .id), !extra.isEmpty {
                throw DecodingError.dataCorruptedError(
                    forKey: .id, in: container,
                    debugDescription: "Personal space scope must not include a company id"
                )
            }
            self = .personal
        case "company":
            let id = try container.decode(String.self, forKey: .id)
            guard Self.isValidCompanyID(id) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .id, in: container,
                    debugDescription: "Company space scope requires a valid non-empty company id"
                )
            }
            self = .company(id: id)
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .kind, in: container,
                debugDescription: "Unknown space scope kind: \(kind)"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .personal:
            try container.encode("personal", forKey: .kind)
        case let .company(id):
            try container.encode("company", forKey: .kind)
            try container.encode(id, forKey: .id)
        }
    }
}

/// Decision A10: voice capture boundary across spaces.
///
/// Inside a company space, in-app capture is refused before consulting
/// `captureDestinations` or reaching `CaptureController`. System entry points
/// (Action Button, Control Center, Lock Screen) remain personal captures by
/// definition and explicitly target the personal destination only.
public enum SpaceCapturePolicy: Sendable {
    public enum EntryPoint: Hashable, Sendable, CaseIterable {
        case inApp
        case systemActionButton
        case systemControlCenter
        case systemLockScreen

        public var isSystemEntryPoint: Bool { self != .inApp }
    }

    public enum RefusalReason: Equatable, Sendable {
        case companySpaceRecordingDisabled
    }

    public enum Decision: Equatable, Sendable {
        /// Allowed to record in personal space.
        case allowed
        /// System entry point: always targets personal capture only,
        /// regardless of which space is active on screen.
        case allowedPersonalOnly
        /// Refused before consulting capture destinations or starting capture.
        case refused(RefusalReason)

        public var isAllowed: Bool {
            switch self {
            case .allowed, .allowedPersonalOnly: true
            case .refused: false
            }
        }
    }

    public static func evaluate(scope: SpaceScope, entryPoint: EntryPoint) -> Decision {
        switch entryPoint {
        case .inApp:
            switch scope {
            case .personal: .allowed
            case .company: .refused(.companySpaceRecordingDisabled)
            }
        case .systemActionButton, .systemControlCenter, .systemLockScreen:
            .allowedPersonalOnly
        }
    }
}

/// Decision A9: separates company entitlement from `.teamSpace` tab placement.
///
/// When `spaceSwitchEnabled` is true, removing the `.teamSpace` bottom tab
/// does not remove company access: company rooms open on the scoped Chats stack
/// under `SpaceScope.company(id:)`. Losing `hasCompanyEntitlement` always
/// refuses company routes, clears company navigation, and returns to `.personal`.
public struct SpaceScopedRouting: Equatable, Sendable {
    public enum CompanyDestination: Equatable, Sendable {
        /// Legacy bar: open on the dedicated `.teamSpace` bottom tab.
        case teamSpaceTab
        /// RD-5 bar: switch to `.company(id:)` on the scoped Chats stack.
        case scopedChats(SpaceScope)
        /// Company access is unavailable or the target company is missing/unconfirmed.
        case denied
    }

    public enum EntitlementTransition: Equatable, Sendable {
        /// Existing navigation may remain in place.
        case keep
        /// Entitlement or membership was lost: clear company navigation and
        /// fall back to `.personal`.
        case clearCompanyNavigation(fallbackScope: SpaceScope)
    }

    public var hasCompanyEntitlement: Bool
    public var spaceSwitchEnabled: Bool

    public init(hasCompanyEntitlement: Bool, spaceSwitchEnabled: Bool = false) {
        self.hasCompanyEntitlement = hasCompanyEntitlement
        self.spaceSwitchEnabled = spaceSwitchEnabled
    }

    /// Whether the dedicated `.teamSpace` bottom tab is shown in the root bar.
    /// Distinct from `hasCompanyEntitlement`: when `spaceSwitchEnabled` is true,
    /// the tab is gone while company access remains available through `SpaceScope`.
    public var teamSpaceTabShown: Bool {
        hasCompanyEntitlement && !spaceSwitchEnabled
    }

    /// Whether selecting the `.teamSpace` bottom tab directly is permitted.
    public var allowsTeamSpaceTabSelection: Bool {
        teamSpaceTabShown
    }

    /// Resolves where a company room or company root should open.
    public func companyDestination(
        companyID: String? = nil,
        currentScope: SpaceScope = .personal,
        confirmedCompanyIDs: Set<String>? = nil
    ) -> CompanyDestination {
        guard hasCompanyEntitlement else { return .denied }
        if !spaceSwitchEnabled {
            if let confirmedCompanyIDs, let companyID, !companyID.isEmpty,
               (!SpaceScope.isValidCompanyID(companyID) || !confirmedCompanyIDs.contains(companyID)) {
                return .denied
            }
            return .teamSpaceTab
        }
        let targetID: String?
        if let companyID, !companyID.isEmpty {
            targetID = companyID
        } else {
            targetID = currentScope.companyID
        }
        guard let targetID, SpaceScope.isValidCompanyID(targetID) else { return .denied }
        if let confirmedCompanyIDs, !confirmedCompanyIDs.contains(targetID) {
            return .denied
        }
        return .scopedChats(.company(id: targetID))
    }

    /// Pure route-ownership check for warm and cold navigation: verifies that
    /// the selected tab and active `SpaceScope` match a personal or company
    /// destination under the current tab-placement mode.
    public func matchesRoute(
        isTeamSpace: Bool,
        companyID: String?,
        selectedTabIsHome: Bool,
        selectedTabIsTeamSpace: Bool,
        currentScope: SpaceScope
    ) -> Bool {
        if isTeamSpace {
            if spaceSwitchEnabled {
                guard selectedTabIsHome, let companyID, SpaceScope.isValidCompanyID(companyID) else {
                    return false
                }
                return currentScope == .company(id: companyID)
            }
            return selectedTabIsTeamSpace
        }
        if spaceSwitchEnabled {
            return selectedTabIsHome && currentScope == .personal
        }
        return selectedTabIsHome
    }

    /// Pure decision: whether selecting `nextScope` invalidates a retained
    /// company navigation path owned by `retainedCompanyID`.
    ///
    /// Moving to `.personal` preserves the retained company path so returning
    /// to the same company can resume it (subject to membership reconciliation).
    /// Entering any different company — directly or after visiting `.personal` —
    /// clears the prior company's retained room/path so it can never leak
    /// across company scopes. If a company path is retained without a valid
    /// owner, entering any company scope fails closed and clears it.
    public static func shouldClearRetainedCompanyNavigation(
        whenSelecting nextScope: SpaceScope,
        hasRetainedCompanyNavigation: Bool,
        retainedCompanyID: String?
    ) -> Bool {
        guard hasRetainedCompanyNavigation else { return false }
        switch nextScope {
        case .personal:
            return false
        case let .company(targetID):
            guard let retainedCompanyID, SpaceScope.isValidCompanyID(retainedCompanyID) else {
                return true
            }
            return retainedCompanyID != targetID
        }
    }

    /// Evaluates whether company navigation must be cleared after entitlement
    /// or confirmed membership changes.
    ///
    /// Checks both the active `currentScope` AND any `retainedCompanyID` so a
    /// retained company path is cleared immediately if membership in that
    /// company is lost while the user is currently in `.personal`.
    public func reconcile(
        currentScope: SpaceScope,
        hasCompanyNavigation: Bool,
        confirmedCompanyIDs: Set<String>? = nil,
        retainedCompanyID: String? = nil
    ) -> EntitlementTransition {
        guard hasCompanyEntitlement else {
            if currentScope.isCompany || hasCompanyNavigation || retainedCompanyID != nil {
                return .clearCompanyNavigation(fallbackScope: .personal)
            }
            return .keep
        }
        if let confirmedCompanyIDs {
            if currentScope.isCompany {
                let next = currentScope.reconciled(confirmedCompanyIDs: confirmedCompanyIDs)
                if next != currentScope {
                    return .clearCompanyNavigation(fallbackScope: next)
                }
            }
            if hasCompanyNavigation {
                if let retainedCompanyID {
                    if !SpaceScope.isValidCompanyID(retainedCompanyID)
                        || !confirmedCompanyIDs.contains(retainedCompanyID) {
                        return .clearCompanyNavigation(
                            fallbackScope: currentScope.reconciled(confirmedCompanyIDs: confirmedCompanyIDs)
                        )
                    }
                    if let activeID = currentScope.companyID, retainedCompanyID != activeID {
                        return .clearCompanyNavigation(fallbackScope: currentScope)
                    }
                } else if confirmedCompanyIDs.isEmpty {
                    return .clearCompanyNavigation(
                        fallbackScope: currentScope.reconciled(confirmedCompanyIDs: confirmedCompanyIDs)
                    )
                }
            }
        }
        return .keep
    }
}
