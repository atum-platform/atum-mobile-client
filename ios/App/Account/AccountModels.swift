import AtumChat
import AtumNativeAPI
import Foundation
import Synchronization

enum AccountNotificationState: Equatable, Sendable {
    case unknown
    case notDetermined
    case on
    case off
}

enum RecoveryKeyLoadResult: Sendable {
    case value(String)
    case unavailable
}

enum RecoveryRestoreResult: Equatable, Sendable {
    case restored
    case rejected
    case failed
}

/// One assistant in Settings > Assistants, taken from the same roster rows Home
/// draws (so its name and photo are Home's), plus the one-line title it was
/// given and whether its chat has reached this phone.
struct AccountAssistantSummary: Identifiable, Hashable, Sendable {
    let roomID: String
    let name: String
    let title: String?
    /// The photo Home draws: the assistant's Matrix avatar (`mxc://`), else a
    /// hosted HTTPS photo with its checksum. Both nil shows the monogram.
    var matrixAvatarURL: String? = nil
    var avatarURL: URL? = nil
    var avatarSHA256: String? = nil
    /// Atum's own default assistant, drawn with the eclipse face as on Home.
    var isAtum = false
    /// The account's default assistant from the roster metadata. The card is
    /// the same one as every other assistant's; the flag only selects its face
    /// and the name privileges.
    var isPrimary = false
    /// The platform's assistant slug when the roster carries one, for the
    /// card's bot-handle line.
    var botHandle: String? = nil
    /// False while the assistant's chat has not reached this phone yet: it is
    /// listed as being prepared, and there is no card to open.
    var isReady = true
    var isCachedDisplay = false

    var id: String { roomID }
}

/// How this phone is connected, as This iPhone says it: the same story the
/// desktop tells on its This Mac page (connected, offline, not connected).
enum AccountConnectionState: Equatable, Sendable {
    case connecting
    case ready
    case offline
    case error
}

/// The outcome of one inline profile write. Validation happens before any
/// write, so a failure here is the server or the network refusing it.
enum AccountProfileSaveResult: Equatable, Sendable {
    case saved
    case failed
}

/// A profile photo already squared and re-encoded for the Matrix media
/// repository (JPEG, at most 2 MiB, no source metadata).
struct AccountProfilePhoto: Equatable, Sendable {
    let mimeType: String
    let data: Data
}

struct AccountPresentation: Equatable {
    let matrixUserID: String
    let displayName: String?
    /// The person's own Matrix avatar (`mxc://`), drawn through the SDK media
    /// cache; nil shows their initial.
    var avatarURL: String?
    var offersHistoryRecovery: Bool
    var holdsRecoveryKey: Bool
    var recoveryKeySavedOnThisPhone: Bool
    var signOutInProgress: Bool
    var signOutFailureToken: UInt64
    let version: String
    var assistants: [AccountAssistantSummary]
    var settingsCapabilities: AccountSettingsCapabilities
    /// The platform names another person as Founder, so the existing Contact
    /// Atum row can open the canonical Founder chat instead of staying inert.
    var founderContactAvailable: Bool
    var founderContactTitle: String
    /// The phone's own connection, for the This iPhone rows.
    var connection: AccountConnectionState
    /// The person's own handle as the alias directory reports it. Nil until
    /// the phone reads `GET /aliases/current` (plan SV-4): the handle is then
    /// left out, never guessed from the Matrix ID.
    var directoryHandle: String?
    /// Whether the account's recovery is on (desktop `RecoveryRow`).
    var recoveryStatus: AccountRecoveryStatus

    init(matrixUserID: String,
         displayName: String?,
         offersHistoryRecovery: Bool,
         holdsRecoveryKey: Bool,
         recoveryKeySavedOnThisPhone: Bool,
         signOutInProgress: Bool,
         signOutFailureToken: UInt64,
         version: String,
         assistants: [AccountAssistantSummary] = [],
         settingsCapabilities: AccountSettingsCapabilities = .phone,
         founderContactAvailable: Bool = false,
         founderContactTitle: String = "Contact us",
         avatarURL: String? = nil,
         connection: AccountConnectionState = .ready,
         directoryHandle: String? = nil,
         recoveryStatus: AccountRecoveryStatus = .unknown) {
        self.matrixUserID = matrixUserID
        self.displayName = displayName
        self.avatarURL = avatarURL
        self.offersHistoryRecovery = offersHistoryRecovery
        self.holdsRecoveryKey = holdsRecoveryKey
        self.recoveryKeySavedOnThisPhone = recoveryKeySavedOnThisPhone
        self.signOutInProgress = signOutInProgress
        self.signOutFailureToken = signOutFailureToken
        self.version = version
        self.assistants = assistants
        self.settingsCapabilities = settingsCapabilities
        self.founderContactAvailable = founderContactAvailable
        self.founderContactTitle = founderContactTitle
        self.connection = connection
        self.directoryHandle = directoryHandle
        self.recoveryStatus = recoveryStatus
    }

    /// The name the person set, or nil: never their Matrix ID or its opaque
    /// localpart (desktop `matrixPersonName`).
    var profileName: String? { MatrixPersonName.name(displayName, userID: matrixUserID) }

    /// Their public @handle, only when the alias directory said it is theirs
    /// (`GET /aliases/current`). Never derived from the Matrix ID: a new
    /// account's ID is `@user-<32 hex>`, and even a readable early ID's
    /// localpart may belong to someone else in the directory.
    var publicHandle: String? { MatrixPersonName.validHandle(directoryHandle).map { "@" + $0 } }

    /// What Settings calls the person (desktop `useOwnName`): the name they
    /// set, else their @handle, else a readable early localpart, else the
    /// word for someone unnamed. Never a Matrix ID.
    func name(unnamed: String) -> String {
        MatrixPersonName.label(name: displayName, handle: directoryHandle,
                               userID: matrixUserID, unnamed: unnamed).name
    }

    /// The @handle line under the name, only when it says something the
    /// name does not (desktop `ownHandleLine`).
    func handleLine(unnamed: String) -> String? {
        guard let publicHandle, publicHandle != name(unnamed: unnamed) else { return nil }
        return publicHandle
    }
}

/// The exported words for someone with no name ("Atum user") and a chat with
/// no name ("Untitled chat"), for code that names people and rooms off the
/// main actor (the Matrix session's member, search and room reads), which has
/// no design to ask. `LiveDesign` sets them from the export when it loads.
enum PeopleNameWords {
    private static let words = Mutex<(unnamed: String, untitledChat: String)>(("", ""))

    static func configure(unnamed: String, untitledChat: String) {
        words.withLock { $0 = (unnamed, untitledChat) }
    }

    static var unnamed: String { words.withLock { $0.unnamed } }
    static var untitledChat: String { words.withLock { $0.untitledChat } }

    /// What a list calls a person: the name they set, else a readable early
    /// localpart, else the unnamed word. Never a Matrix ID.
    static func person(_ raw: String?, userID: String) -> String {
        MatrixPersonName.shown(raw, userID: userID, unnamed: unnamed)
    }

    /// What a list calls a room: its readable name, else the unnamed word for
    /// a one-to-one chat, else "Untitled chat". Never a Matrix or room ID.
    static func room(_ raw: String?, isDirect: Bool) -> String {
        MatrixPersonName.readableRoomName(raw) ?? (isDirect ? unnamed : untitledChat)
    }
}

enum AccountSignOutResult {
    case signedOut
    case interrupted(RecoverySignOutInterruption)
    case failed
}

struct AccountActions {
    var readNotificationState: @MainActor @Sendable () async -> AccountNotificationState
    var requestNotifications: @MainActor @Sendable () async -> AccountNotificationState
    var openNotificationSettings: @MainActor () -> Void
    var openAppSettings: @MainActor () -> Void
    var loadRecoveryKey: @MainActor @Sendable () async -> RecoveryKeyLoadResult
    var markRecoveryKeySaved: @MainActor () -> Void
    var restoreMessages: @MainActor @Sendable (String) async -> RecoveryRestoreResult
    var signOut: @MainActor @Sendable (_ confirmedRecoverySaved: Bool, _ allowUnfinishedRecovery: Bool)
        async -> AccountSignOutResult
    var openWebPage: @MainActor (URL) -> Void
    /// The person's own Matrix profile (display name and avatar), written with
    /// the SDK's account calls exactly as the desktop's profile editor does.
    /// Nil hides the inline editing affordances; the profile is then read-only.
    var saveProfileName: (@MainActor (String) async -> AccountProfileSaveResult)? = nil
    var saveProfilePhoto: (@MainActor (AccountProfilePhoto?) async -> AccountProfileSaveResult)? = nil
    var loadAvatarThumbnail: (@MainActor (String, Int) async -> Data?)? = nil
    /// Matrix ignore list (`m.ignored_user_list`): Privacy's "Ignored people",
    /// where a person is unignored. Nil hides the row.
    var ignoredPeople: (@MainActor () async -> [IgnoredPerson]?)? = nil
    var setIgnored: (@MainActor (String, Bool) async -> Bool)? = nil
    /// Settings › Your devices: the account's other sessions, newest first.
    /// Nil hides the list; a nil answer is a failed read.
    var loadDevices: (@MainActor () async -> [AccountDevice]?)? = nil
    /// The sign-in server's own page for signing one of those devices out,
    /// where the person confirms (desktop `endDeviceSession`). Nil: the rows
    /// offer no sign-out. A nil answer means the page could not be found.
    var deviceSignOutURL: (@MainActor (String) async -> URL?)? = nil
    /// Your devices › Approve on this iPhone (phone approvals slice 2b). Nil,
    /// or a model whose server has not advertised phone registration, hides
    /// the row.
    var phoneApprovals: PhoneApprovalSettingsModel? = nil
    /// Settings › Connections: the account's plans, OpenCode Go and data and
    /// tools (`account_connections_read`). Nil keeps the "Not available yet" row.
    var accountConnections: AccountConnectionsActions? = nil
    /// Settings › Encrypted messages › Private chats (ML5). Nil hides the row
    /// and keeps sign-out exactly as before.
    var security: SecurityActions? = nil
    var signOutKeepingRecovery: (@MainActor @Sendable (UUID) async -> Bool)? = nil
    /// REL-B2: the account's answer to "Allow AI providers to process your
    /// task?" (Settings › Privacy › Memory, the design export's Settings row),
    /// so the post-sign-in answer can be changed either way. Nil hides the row.
    var aiProviderConsent: AccountAIProviderConsent? = nil
    /// REL-DEL: Settings › Account › Delete account… in the app. Nil keeps
    /// the email request (`DeleteAccountRequestSheet`), which the native
    /// sheet also falls back to while the server has deletion switched off.
    var accountDeletion: AccountDeletionActions? = nil
    /// Settings › Account › Public handle: the person's own directory calls
    /// (`spec/public-handles/v1`). Nil keeps the read-only handle row.
    var publicHandle: AccountHandleActions? = nil
}

/// The signed-in person's own public handle (Settings › Account). Every call
/// is bound to `accountID` and the domain client it was made with; a newer
/// account or session refuses (`cancelled`) rather than acting as the old
/// one. None of these name an assistant, owner or target: the platform
/// takes the person from the bearer. The handle is an alias over the
/// permanent Matrix ID, never the sign-in name or the display name.
struct AccountHandleActions {
    let accountID: String
    /// `GET aliases/current`, strict: a handle, or `.none`. A failure is
    /// never "no handle".
    let current: @MainActor () async throws -> AliasCurrentResponse
    /// `GET aliases/check?handle=`, advisory and budgeted (30 in ten
    /// minutes, 200 a day): asked once typing pauses, never per keystroke.
    let check: @MainActor (NativeHandle) async throws -> AgentAliasCheck
    /// `POST aliases/claim {handle, requestId}`: a first handle. Starts no
    /// 30-day wait.
    let claim: @MainActor (PersonAliasClaimRequest) async throws -> AgentAliasAssignment
    /// `POST aliases/rename {from, handle, requestId}`: once per rolling 30
    /// days; the old handle stops resolving at once and is held for this
    /// person for 30 days. No redirect and no undo.
    let rename: @MainActor (PersonAliasRenameRequest) async throws -> AgentAliasAssignment
}

/// What the person's handle editor says after a directory call failed, as a
/// `shared.matrix-alias-copy.copy.<key>`, or the day a rename cooldown ends.
enum AccountHandleNotice: Equatable {
    case copy(String)
    case tooSoon(Date)

    /// A rename's `alias_rename_too_soon` names the day (now plus
    /// `Retry-After`); a spent check budget is "limit"; claims not open yet
    /// is "closed", never a permission problem. A person has no assistant to
    /// lose, so a 404 (a Shell without the route) reads as "failed".
    static func after(_ error: Error, renaming: Bool, now: Date) -> AccountHandleNotice {
        if case .cancelled? = error as? NativeDomainClientFailure { return .copy("cancelled") }
        if renaming, let wait = AgentAliasRefusal.renameWait(error), wait > 0 {
            return .tooSoon(now.addingTimeInterval(TimeInterval(wait)))
        }
        switch AgentAliasRefusal.from(error) {
        case .limit: return .copy("limit")
        case .invalid: return .copy("invalid")
        case .authentication: return .copy("authentication")
        case .denied: return .copy("denied")
        case .closed: return .copy("closed")
        case .conflict: return .copy("conflict")
        case .missing, .unavailable: return .copy("failed")
        }
    }

    /// Whether a sent claim or rename has no known answer, so it must be
    /// kept and resent exactly as it was (same request ID and body) for the
    /// platform to replay rather than change twice. A refusal is an answer.
    static func leavesChangeUnanswered(_ error: Error) -> Bool {
        if case .cancelled? = error as? NativeDomainClientFailure { return true }
        return AgentAliasRefusal.from(error) == .unavailable
    }

    /// How long a spent check budget pauses further checks: the platform's
    /// `Retry-After`, else a minute. Nil when the check was not rate limited.
    static func checkPause(after error: Error) -> TimeInterval? {
        guard case let .limit(seconds) = AgentAliasRefusal.from(error) else { return nil }
        return TimeInterval(max(seconds ?? 60, 1))
    }
}

/// REL-B2: the Settings switch's value and its write (local, cannot fail).
struct AccountAIProviderConsent {
    let allowed: Bool
    let set: @MainActor (Bool) -> Void
}

/// The desktop's display-name rule (`matrixProfileDisplayName`,
/// `MATRIX_PROFILE_NAME_MAX`), applied before any write: whitespace runs become
/// one space and the ends are trimmed; the result must not be empty, must not
/// exceed 64 characters (Unicode scalars, as the desktop counts) and must not
/// hold control characters. A name outside the rule is refused, never cut down:
/// shortening it would write a name nobody typed.
enum AccountProfileName {
    static let maximumLength = 64

    enum Validation: Equatable {
        case valid(String)
        case empty
        /// Over the limit or holding a control character.
        case invalid
    }

    static func validate(_ value: String) -> Validation {
        let name = value.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if name.isEmpty { return .empty }
        if name.unicodeScalars.count > maximumLength
            || name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) {
            return .invalid
        }
        return .valid(name)
    }
}
