import CryptoKit
import Foundation

/// REL-B2 (App Store guideline 5.1.2(i)): the person's answer to "Allow
/// third-party AI for assistants?" (`AIConsentPendingCopy`). Assistants answer
/// through Atum's AI gateway and OpenRouter, so what the person sends an
/// assistant reaches a third-party model provider.
public enum AIProviderConsentChoice: String, Equatable, Sendable {
    /// Allow: assistant chats, Share and Forward reach assistants.
    case allowed
    /// Not now: person-to-person chat keeps working; any chat an assistant
    /// reads shows the question in place of the composer until the person
    /// allows.
    case declined
}

/// One answer and when it was given (milliseconds since 1970). The time
/// decides which of two answers wins when the device and the account
/// disagree. An answer stored before REL-B4/B2 finalize has no time and
/// reads as 0, so any account answer replaces it.
public struct AIProviderConsentRecord: Equatable, Sendable {
    public var choice: AIProviderConsentChoice
    public var updatedAt: Int64

    public init(choice: AIProviderConsentChoice, updatedAt: Int64) {
        self.choice = choice
        self.updatedAt = updatedAt
    }

    /// The account's copy lives in the person's own Matrix global account
    /// data under this type (`PUT /user/{me}/account_data/{type}`): private to
    /// the account, kept by the homeserver, read by every signed-in device.
    public static let accountDataType = "io.atum.ai_provider_consent"

    /// `{"v":1,"choice":"allowed","updated_at":1764567890123}`.
    public var accountDataJSON: String {
        "{\"v\":1,\"choice\":\"\(choice.rawValue)\",\"updated_at\":\(updatedAt)}"
    }

    /// Nil for anything but a well-formed v1 record: a damaged or unknown
    /// value never reads as Allow.
    public static func decode(accountDataJSON json: String?) -> AIProviderConsentRecord? {
        guard let data = json?.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (object["v"] as? NSNumber)?.intValue == 1,
              let raw = object["choice"] as? String, let choice = AIProviderConsentChoice(rawValue: raw),
              let at = object["updated_at"] as? NSNumber, at.int64Value >= 0 else { return nil }
        return AIProviderConsentRecord(choice: choice, updatedAt: at.int64Value)
    }
}

/// The choice is per ACCOUNT. The account's copy is Matrix account data
/// (`AIProviderConsentRecord.accountDataType`); this store is the device's
/// cache of it, so the gate answers at once, offline, and without holding
/// sign-in. `AIProviderConsentSync` reconciles the two after sign-in. The
/// cache survives sign-out, so signing the same account back in never asks
/// again; another account on the same phone has its own entry. The key holds
/// a digest of the Matrix user ID, not the ID itself.
public final class AIProviderConsentStore {
    public static let keyPrefix = "com.atum.mobile.ai-provider-consent.v1."
    /// The answer's time sits beside the answer, so a value written before
    /// the time existed still reads (as time 0).
    static let timeSuffix = ".at"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Nil until the person answers. An unreadable value reads as unanswered,
    /// never as Allow.
    public func choice(accountID: String) -> AIProviderConsentChoice? {
        record(accountID: accountID)?.choice
    }

    public func record(accountID: String) -> AIProviderConsentRecord? {
        guard !accountID.isEmpty, let raw = defaults.string(forKey: Self.key(accountID: accountID)),
              let choice = AIProviderConsentChoice(rawValue: raw) else { return nil }
        let at = (defaults.object(forKey: Self.key(accountID: accountID) + Self.timeSuffix) as? NSNumber)?.int64Value
        return AIProviderConsentRecord(choice: choice, updatedAt: max(0, at ?? 0))
    }

    public func record(_ choice: AIProviderConsentChoice, accountID: String, at: Int64 = 0) {
        store(AIProviderConsentRecord(choice: choice, updatedAt: at), accountID: accountID)
    }

    public func store(_ record: AIProviderConsentRecord, accountID: String) {
        guard !accountID.isEmpty else { return }
        let key = Self.key(accountID: accountID)
        defaults.set(record.choice.rawValue, forKey: key)
        defaults.set(NSNumber(value: record.updatedAt), forKey: key + Self.timeSuffix)
    }

    public static func key(accountID: String) -> String {
        let seed = Data(("atum-ai-provider-consent-v1\0" + accountID).utf8)
        let hex = SHA256.hash(data: seed).map { String(format: "%02x", $0) }.joined()
        return keyPrefix + String(hex.prefix(32))
    }
}

/// Device cache ↔ account record, after sign-in and after each answer.
public enum AIProviderConsentSync {
    public struct Resolution: Equatable, Sendable {
        /// Write this into the device cache (the account's answer is newer).
        public var adopt: AIProviderConsentRecord?
        /// Write this to the account (the device's answer is newer, or the
        /// account has none yet).
        public var upload: AIProviderConsentRecord?
    }

    /// The newer answer wins. A tie keeps the account's copy, so two devices
    /// settle on one value.
    public static func resolve(local: AIProviderConsentRecord?, remote: AIProviderConsentRecord?) -> Resolution {
        switch (local, remote) {
        case (nil, nil):
            return Resolution()
        case let (local?, nil):
            return Resolution(upload: local)
        case let (nil, remote?):
            return Resolution(adopt: remote)
        case let (local?, remote?):
            if local == remote { return Resolution() }
            return local.updatedAt > remote.updatedAt ? Resolution(upload: local) : Resolution(adopt: remote)
        }
    }
}

/// What the phone knows of a room's members when the consent rule asks.
/// An incomplete Matrix member read is `unknown`, never an empty list: an
/// empty list would read as "no assistant here".
public enum AIProviderConsentMembership: Equatable, Sendable {
    /// The SDK's complete member list (the room row's confirmed members, or
    /// the synchronized read voice notes use as their people-room proof).
    case known(Set<String>)
    /// Not read yet, or the read did not cover every member.
    case unknown
}

/// Where the choice applies. Pure, so the sign-in, chat, Share and Forward
/// paths share one rule.
public enum AIProviderConsentPolicy {
    /// How long a read of the account's server copy proves the answer for
    /// assistant sends. Another device can switch the answer off at any
    /// time, and the SDK has no listener for a custom account-data type, so
    /// the phone reads the server copy again on foreground, on sync recovery
    /// and before an assistant send once this has passed.
    public static let accountProofLifetime: TimeInterval = 120

    /// Whether a server read made at `provenAt` still proves the answer.
    public static func accountProofIsFresh(provenAt: Date?, now: Date) -> Bool {
        guard let provenAt else { return false }
        let age = now.timeIntervalSince(provenAt)
        return age >= 0 && age < accountProofLifetime
    }

    /// The membership-aware form of `roomReachesAssistant`. Unknown members
    /// fail closed for people and group rooms: an assistant may be one of
    /// them. App bots stay outside the rule either way.
    public static func roomReachesAssistant(_ context: RoomContext, membership: AIProviderConsentMembership,
                                            companyAgentUserIDs: Set<String> = []) -> Bool {
        switch membership {
        case let .known(members):
            return roomReachesAssistant(context, memberUserIDs: members, companyAgentUserIDs: companyAgentUserIDs)
        case .unknown:
            return context.kind != .appBot
        }
    }

    /// Share and Forward destinations: unknown membership is gated until the
    /// member list is known.
    public static func gatesRoom(_ context: RoomContext, membership: AIProviderConsentMembership,
                                 companyAgentUserIDs: Set<String> = [],
                                 choice: AIProviderConsentChoice?) -> Bool {
        !allowsAssistantContent(choice)
            && roomReachesAssistant(context, membership: membership, companyAgentUserIDs: companyAgentUserIDs)
    }

    /// The dispatch fence (chat send, failed-send retry, queue wake): a room
    /// no assistant reads always dispatches; one an assistant reads (or may
    /// read) dispatches only on Allow backed by a fresh read of the account's
    /// copy, so an Off given on another device stops this one too.
    public static func admitsDispatch(reachesAssistant: Bool, choice: AIProviderConsentChoice?,
                                      accountProven: Bool) -> Bool {
        !reachesAssistant || (allowsAssistantContent(choice) && accountProven)
    }

    /// The one question after sign-in succeeds: only while the account has no
    /// recorded answer, only once the account's copy has been read (or the
    /// read gave up), and never twice in one app session (a dismissal that
    /// recorded nothing waits for the next launch instead of re-presenting).
    public static func promptsAfterSignIn(_ choice: AIProviderConsentChoice?,
                                          dismissedThisSession: Bool,
                                          accountRecordSettled: Bool = true) -> Bool {
        choice == nil && !dismissedThisSession && accountRecordSettled
    }

    /// Content may reach an assistant only after Allow.
    public static func allowsAssistantContent(_ choice: AIProviderConsentChoice?) -> Bool {
        choice == .allowed
    }

    /// Whether an assistant would read what the person sends in this room:
    /// the person's own assistant chat; a Team Space private Chief of Staff
    /// room; a company channel whose open thread is bound to the company
    /// agent; or any room (group, company DM, channel) where one of the
    /// account's agents or a company agent is a member. App bots (Moon,
    /// Andy) are not assistants here: each runs its own server-recorded
    /// disclosure before its first message (`AppOnboardingPolicy`).
    public static func roomReachesAssistant(_ context: RoomContext, memberUserIDs: Set<String>,
                                            companyAgentUserIDs: Set<String> = []) -> Bool {
        switch context.kind {
        case .assistant:
            return true
        case .appBot:
            return false
        case .person, .group:
            if context.isCompanyPrivateCos || context.activeCompanyBinding != nil { return true }
            let agents = (context.knownAgentUserIDs ?? context.agentUserIDs)
                .union(companyAgentUserIDs)
                .subtracting([context.ownUserID])
            return !agents.isDisjoint(with: memberUserIDs)
        }
    }

    /// The composer gate: the room reaches an assistant and the account has
    /// not allowed.
    public static func gatesRoom(_ context: RoomContext, memberUserIDs: Set<String>,
                                 companyAgentUserIDs: Set<String> = [],
                                 choice: AIProviderConsentChoice?) -> Bool {
        !allowsAssistantContent(choice)
            && roomReachesAssistant(context, memberUserIDs: memberUserIDs, companyAgentUserIDs: companyAgentUserIDs)
    }

    /// Forward: an own assistant is no destination until Allow. Forwarding
    /// out of an assistant chat (the source scope) is unchanged.
    public static func forwardScope(_ scope: ForwardRoomScope, destination: Bool,
                                    choice: AIProviderConsentChoice?) -> ForwardRoomScope {
        guard destination, scope == .ownAssistant, !allowsAssistantContent(choice) else { return scope }
        return .unavailable
    }

    /// Forward into any other room an assistant reads (a group or a company
    /// room with an agent member): unavailable until Allow.
    public static func forwardScope(_ scope: ForwardRoomScope, destination: Bool,
                                    roomReachesAssistant: Bool,
                                    choice: AIProviderConsentChoice?) -> ForwardRoomScope {
        guard destination, roomReachesAssistant, !allowsAssistantContent(choice) else {
            return forwardScope(scope, destination: destination, choice: choice)
        }
        return .unavailable
    }
}
