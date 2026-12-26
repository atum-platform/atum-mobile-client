import AtumChat
import Foundation

// REQ-TEAMSPACE-SLACK-UX-NAMED-BOT-01 Wave M2b: pure display parity, owner-editor
// gating and draft rules over the M2a `atum.company-bot-profile/1` read model.
// No SwiftUI or UIKit: the app's Team Space views and `LiveAppModel` read these.

/// Team Space uses the server's effective name, including its localized default.
public struct CompanyBotIdentity: Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        /// The profile answered for the company asked about.
        case profile
        /// No profile (disabled `404`, `403`, unavailable, not loaded, another company).
        case legacyFallback
    }

    public let source: Source
    /// Customization status is independent of the effective name.
    public let isNamed: Bool
    public let displayName: String?
    /// `@<handle>` only once the handle is assigned (a pending hold is not mentionable).
    public let displayHandle: String?
    /// A pending pre-binding hold exists for `pendingHandle`.
    public let pendingHandle: String?
    /// `mxc://` only; anything else is dropped.
    public let avatarMxc: String?
    /// The bot's Matrix user, for mention decoration.
    public let agentUserID: String?
    public let agentState: CompanyBotAgentState?

    public init(source: Source,
                displayName: String?,
                displayHandle: String?,
                pendingHandle: String?,
                avatarMxc: String?,
                agentUserID: String?,
                agentState: CompanyBotAgentState?,
                isNamed: Bool? = nil) {
        self.isNamed = isNamed ?? (displayName != nil)
        self.source = source
        self.displayName = displayName
        self.displayHandle = displayHandle
        self.pendingHandle = pendingHandle
        self.avatarMxc = avatarMxc.flatMap { CompanyBotProfileContract.isValidMxc($0) ? $0 : nil }
        self.agentUserID = agentUserID
        self.agentState = agentState
    }

    public static let legacyFallback = CompanyBotIdentity(
        source: .legacyFallback, displayName: nil, displayHandle: nil, pendingHandle: nil,
        avatarMxc: nil, agentUserID: nil, agentState: nil)

    public func name(fallback: String) -> String { displayName ?? fallback }

    /// Resolves the identity for `companyID` from the store's loaded profile.
    /// A profile for any other company (or none) is the legacy fallback, so one
    /// company's bot never names another's.
    public static func resolve(_ profile: CompanyBotProfileView?, companyID: String?) -> CompanyBotIdentity {
        guard let profile, profile.enabled, profile.companyId.rawValue == companyID else { return .legacyFallback }
        let named = CompanyBotProfilePresentation.effectiveName(profileDisplayName: profile.displayName)
        let handle = CompanyBotProfilePresentation.effectiveHandle(profile.handle)
        return CompanyBotIdentity(
            source: .profile,
            displayName: named,
            displayHandle: profile.handleState == .assigned ? handle : nil,
            pendingHandle: profile.handleState == .pending ? handle : nil,
            avatarMxc: profile.avatarMxc,
            agentUserID: profile.agentUserId,
            agentState: profile.agentState,
            isNamed: profile.isNamed)
    }

    /// The bot's state line copy key, nil while ready (no line).
    public var stateKey: CompanyBotProfilePendingCopy.Key? {
        switch agentState {
        case nil, .ready?: return nil
        case .notProvisioned?: return .stateNotProvisioned
        case .preparing?: return .stateSettingUp
        case .paused?: return .statePaused
        case .attention?: return .stateAttention
        }
    }

    /// Channel mention picker: the bot's own candidate carries its canonical name
    /// and `*_bot` handle. Nothing else changes, and nothing is added (only a
    /// member of the room can be mentioned).
    public func decorate(_ candidates: [MentionCandidate]) -> [MentionCandidate] {
        guard source == .profile, let agentUserID, displayName != nil else { return candidates }
        return candidates.map { candidate in
            guard candidate.userID == agentUserID else { return candidate }
            let handle = displayHandle.map { String($0.dropFirst()) }
            return MentionCandidate(userID: candidate.userID, name: displayName ?? candidate.name, handle: handle)
        }
    }
}

/// Who may see what of the bot profile in Team Space settings.
public enum CompanyBotEditorAccess: Equatable, Sendable {
    /// Disabled (`404`), forbidden (`403`), not loaded, or failed with nothing to show.
    case hidden
    /// Members and admins: the identity card, no edit controls, never the definition.
    case readOnly
    /// The current workspace owner (`canEdit`), not revoked by a write denial.
    case owner

    @available(macOS 14.0, *)
    @MainActor
    public static func resolve(_ store: CompanyBotProfileStore, companyID: String?) -> CompanyBotEditorAccess {
        resolve(state: store.state, profile: store.profile, canEdit: store.canEdit, companyID: companyID)
    }

    @available(macOS 14.0, *)
    public static func resolve(state: CompanyBotProfileStore.State,
                               profile: CompanyBotProfileView?,
                               canEdit: Bool,
                               companyID: String?) -> CompanyBotEditorAccess {
        switch state {
        case .disabled, .forbidden, .idle: return .hidden
        case .loading, .loaded, .failed: break
        }
        guard let profile, profile.enabled, profile.companyId.rawValue == companyID else { return .hidden }
        return canEdit && profile.canEdit && profile.definition != nil ? .owner : .readOnly
    }
}

/// The preset portrait choice in the owner editor. A preset is uploaded to Matrix
/// media first; only the `mxc://` that upload returns is ever written.
public enum CompanyBotPortraitChoice: Equatable, Sendable {
    case unchanged
    case preset(CompanyBotProfilePresentation.PresetPortrait)
    case clear

    /// The write patch once any preset upload answered. Anything that is not an
    /// `mxc://` URI (an `https://` URL included) refuses the save.
    public func patch(uploadedMxc: String?) -> CompanyBotAvatarPatch? {
        switch self {
        case .unchanged: return .unchanged
        case .clear: return .clear
        case .preset:
            guard let uploadedMxc, CompanyBotProfileContract.isValidMxc(uploadedMxc) else { return nil }
            return .set(uploadedMxc)
        }
    }
}

/// What the handle row says under the field, before copy.
public enum CompanyBotHandleNote: Equatable, Sendable {
    case none
    case checking
    case available(handle: String)
    case unavailable(handle: String)
    case reserved(handle: String)
    case suffixRequired
    case invalid
    case checkFailed
    case cooldown(retryAfterSeconds: Int)
    case pending(handle: String)
}

/// The owner's editor draft: every field as typed, against the profile it was
/// opened on. Only changed fields are written; an unchanged legacy name longer
/// than 40 characters never blocks saving another field (Plan §4.1).
public struct CompanyBotProfileEditorDraft: Equatable, Sendable {
    public struct Baseline: Equatable, Sendable {
        public let companyID: String
        public let displayName: String
        public let handle: String
        public let soul: String
        public let avatarMxc: String?
        public let profileRevision: Int64
        public let definitionRevision: Int64
        public let definition: CompanyBotDefinition?
        public let isNamed: Bool
    }

    public private(set) var baseline: Baseline
    public var displayName: String
    public var handle: String
    public var soul: String
    public var portrait: CompanyBotPortraitChoice

    public init(profile: CompanyBotProfileView) {
        let baseline = Self.baseline(profile)
        self.baseline = baseline
        displayName = baseline.displayName
        handle = baseline.handle
        soul = baseline.soul
        portrait = .unchanged
    }

    private static func baseline(_ profile: CompanyBotProfileView) -> Baseline {
        Baseline(companyID: profile.companyId.rawValue,
                 displayName: profile.isNamed ? (profile.customDisplayName ?? profile.displayName) : "",
                 handle: profile.handle ?? "",
                 soul: profile.definition?.soul ?? "",
                 avatarMxc: profile.avatarMxc,
                 profileRevision: profile.profileRevision,
                 definitionRevision: profile.definitionRevision,
                 definition: profile.definition,
                 isNamed: profile.isNamed)
    }

    // MARK: Changes

    public var nameChanged: Bool {
        !CompanyBotProfilePresentation.shouldOmitUnchangedLegacyName(currentDisplayName: baseline.displayName,
                                                                     draftDisplayName: displayName)
    }

    public var soulChanged: Bool { soul != baseline.soul }

    public var portraitChanged: Bool {
        switch portrait {
        case .unchanged: return false
        case .clear: return baseline.avatarMxc != nil
        case .preset: return true
        }
    }

    /// The handle as it would be written, nil when unchanged or empty.
    public var handleChanged: Bool {
        guard case let .valid(normalized, _) = handleValidation else {
            return !handle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && handle.trimmingCharacters(in: .whitespacesAndNewlines) != baseline.handle
        }
        return normalized != baseline.handle
    }

    public var profileChanged: Bool { nameChanged || soulChanged || portraitChanged }
    public var hasChanges: Bool { profileChanged || handleChanged }

    // MARK: Validation

    /// Nil while the name is unchanged (a long legacy name is never re-validated).
    public var nameValidation: CompanyBotProfilePresentation.DisplayNameValidation? {
        guard nameChanged else { return nil }
        return CompanyBotProfilePresentation.validateDisplayName(displayName)
    }

    public var handleValidation: CompanyBotProfilePresentation.HandleValidation {
        CompanyBotProfilePresentation.validateHandleInput(handle)
    }

    public var soulIsValid: Bool { soul.utf8.count <= CompanyBotProfileContract.maximumSoulUTF8Bytes }

    /// The handle may be written: valid, changed, no 30-day cooldown running, and
    /// the latest availability check answered "available" for exactly this handle.
    @available(macOS 14.0, *)
    public func handleSubmittable(check: CompanyBotProfileStore.HandleCheckState,
                                  cooldownUntil: Date?,
                                  now: Date) -> Bool {
        guard handleChanged, case let .valid(normalized, _) = handleValidation else { return false }
        if let cooldownUntil, cooldownUntil > now { return false }
        guard case let .result(response) = check, response.available, response.code == nil,
              response.handle.map({ $0.lowercased() }) == normalized else { return false }
        return true
    }

    /// The Save button is live: something changed, every changed field passes, and
    /// a changed handle is submittable (never submitting into a guaranteed failure).
    @available(macOS 14.0, *)
    public func canSave(check: CompanyBotProfileStore.HandleCheckState,
                        cooldownUntil: Date?,
                        now: Date,
                        isSaving: Bool) -> Bool {
        guard !isSaving, hasChanges, soulIsValid else { return false }
        if let nameValidation, case .invalid = nameValidation { return false }
        if soulChanged, baseline.definition == nil { return false }
        if handleChanged, !handleSubmittable(check: check, cooldownUntil: cooldownUntil, now: now) { return false }
        return true
    }

    /// The note under the handle field.
    @available(macOS 14.0, *)
    public func handleNote(check: CompanyBotProfileStore.HandleCheckState,
                           cooldownSeconds: Int?,
                           cooldownUntil: Date?,
                           pendingHandle: String?,
                           now: Date) -> CompanyBotHandleNote {
        if let cooldownUntil, cooldownUntil > now {
            let remaining = Int(cooldownUntil.timeIntervalSince(now).rounded(.up))
            return .cooldown(retryAfterSeconds: max(1, cooldownSeconds.map { min($0, remaining) } ?? remaining))
        }
        guard handleChanged else {
            if let pendingHandle { return .pending(handle: String(pendingHandle.drop(while: { $0 == "@" }))) }
            return .none
        }
        switch handleValidation {
        case .invalid(.missingBotSuffix): return .suffixRequired
        case .invalid(.empty): return .none
        case .invalid: return .invalid
        case let .valid(normalized, _):
            switch check {
            case .idle: return .none
            case .checking: return .checking
            case .failed: return .checkFailed
            case let .result(response):
                guard response.handle == nil || response.handle?.lowercased() == normalized else { return .checking }
                if response.available { return .available(handle: normalized) }
                switch response.code {
                case .aliasReserved?: return .reserved(handle: normalized)
                case .aliasBotSuffixRequired?: return .suffixRequired
                case .aliasInvalid?: return .invalid
                case .aliasUnavailable?, nil: return .unavailable(handle: normalized)
                }
            }
        }
    }

    // MARK: Write

    /// The profile write's fields, nil when the profile part is unchanged or invalid.
    /// `avatarPatch` is the uploaded preset's patch (`CompanyBotPortraitChoice.patch`).
    public struct ProfileWrite: Equatable, Sendable {
        public let expectedProfileRevision: Int64
        public let expectedDefinitionRevision: Int64?
        public let displayName: String?
        public let avatarMxc: CompanyBotAvatarPatch
        public let definition: CompanyBotDefinition?
    }

    public func profileWrite(avatarPatch: CompanyBotAvatarPatch) -> ProfileWrite? {
        guard profileChanged else { return nil }
        if case .preset = portrait {
            guard case let .set(uri) = avatarPatch, CompanyBotProfileContract.isValidMxc(uri) else { return nil }
        }
        var name: String?
        if let nameValidation {
            guard case let .valid(normalized) = nameValidation else { return nil }
            name = normalized
        }
        var definition: CompanyBotDefinition?
        if soulChanged {
            guard let current = baseline.definition,
                  let next = try? CompanyBotDefinition(soul: soul, modelAlias: current.modelAlias,
                                                       reasoning: current.reasoning, skills: current.skills)
            else { return nil }
            definition = next
        }
        return ProfileWrite(expectedProfileRevision: baseline.profileRevision,
                            expectedDefinitionRevision: definition == nil ? nil : baseline.definitionRevision,
                            displayName: name,
                            avatarMxc: portraitChanged ? avatarPatch : .unchanged,
                            definition: definition)
    }

    /// The store's conflict-preserving snapshot of this draft.
    public var storeDraft: CompanyBotProfileDraft? {
        var draft = CompanyBotProfileDraft(displayName: nameChanged ? displayName : nil,
                                           avatarMxc: portrait == .clear && portraitChanged ? .clear : .unchanged,
                                           soul: soulChanged ? soul : nil,
                                           handle: handleChanged ? handle : nil)
        if case let .preset(preset) = portrait { draft.preset = preset }
        return draft.isEmpty ? nil : draft
    }

    /// Re-opens a draft from the store's preserved snapshot (a sheet re-created
    /// after a `409`): the typed name and instructions survive.
    public mutating func apply(_ preserved: CompanyBotProfileDraft?) {
        guard let preserved else { return }
        if let name = preserved.displayName { displayName = name }
        if let soul = preserved.soul { self.soul = soul }
        if let handle = preserved.handle { self.handle = handle }
        if let preset = preserved.preset { portrait = .preset(preset) }
        if preserved.avatarMxc == .clear { portrait = .clear }
    }

    /// After a revision conflict (or any newer read of the same company): the
    /// baseline moves to the latest profile, fields the owner edited keep the
    /// owner's text, and untouched fields take the server's new value.
    public mutating func rebase(onto profile: CompanyBotProfileView) {
        guard profile.companyId.rawValue == baseline.companyID,
              profile.profileRevision >= baseline.profileRevision else { return }
        let keepName = nameChanged
        let keepHandle = handleChanged
        let keepSoul = soulChanged
        baseline = Self.baseline(profile)
        if !keepName { displayName = baseline.displayName }
        if !keepHandle { handle = baseline.handle }
        if !keepSoul { soul = baseline.soul }
    }
}

/// REQ-TEAMSPACE-BOT-PROFILE-HEADER-CLICK-01: the company bot inside a Team Space
/// chat (Slack-style clickable profile). Pure gating for the chat surfaces: which
/// chats get the bot's context, which rows are the bot's, and the name a bot row
/// shows. The bot's identity itself is `CompanyBotIdentity` (one company at a time).
public enum CompanyBotChatPolicy {
    /// A Message tap can cross two sheet dismissals. Only the originating
    /// account, company and room can consume it, once per dismissal.
    public struct Scope: Equatable, Sendable {
        public let accountGeneration: UInt64
        public let companyID: String
        public let roomID: String

        public init(accountGeneration: UInt64, companyID: String, roomID: String) {
            self.accountGeneration = accountGeneration
            self.companyID = companyID
            self.roomID = roomID
        }

        public static func consumeMessage(_ pending: inout Self?, current: Self?) -> Bool {
            defer { pending = nil }
            guard let pending else { return false }
            return pending == current
        }
    }

    /// A chat gets the company bot's context only when it is a verified Team Space
    /// room (a channel or the bot's private DM) of the open company. An unverified
    /// bot-DM claim (`neutralRoomFace`), a Personal chat (no company) and another
    /// company's room never do.
    public static func admits(roomCompanyID: String?, activeCompanyID: String?, neutralRoomFace: Bool) -> Bool {
        guard !neutralRoomFace, let roomCompanyID, !roomCompanyID.isEmpty else { return false }
        return roomCompanyID == activeCompanyID
    }

    /// A message row was sent by the company bot: never my own message; in the
    /// bot's private DM every incoming message is the bot's (the room is the pair);
    /// elsewhere only the profile's own Matrix user, and only while the profile
    /// answered for this company (a fallback identity matches nobody).
    public static func isBotSender(senderID: String,
                                   isOwn: Bool,
                                   identity: CompanyBotIdentity,
                                   isPrivateBotDM: Bool,
                                   neutralRoomFace: Bool) -> Bool {
        guard !neutralRoomFace, !isOwn, !senderID.isEmpty else { return false }
        if isPrivateBotDM { return true }
        guard identity.source == .profile, let agent = identity.agentUserID, !agent.isEmpty else { return false }
        return agent == senderID
    }

    /// The name a bot row shows: the profile's canonical name over a stale Matrix
    /// display name; without a profile, the Matrix name, then the fallback.
    public static func senderName(identity: CompanyBotIdentity, matrixName: String?, fallback: String) -> String {
        if identity.source == .profile, let name = identity.displayName, !name.isEmpty { return name }
        if let matrixName, !matrixName.isEmpty { return matrixName }
        return fallback
    }
}
