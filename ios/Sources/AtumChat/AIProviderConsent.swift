import CryptoKit
import Foundation

/// REL-B2 (App Store guideline 5.1.2(i)): the person's answer to the exported
/// `mobilePhoneCopy.aiConsentTitle` question, "Allow AI providers to process
/// your task?". Assistants answer through Atum's AI gateway and OpenRouter, so
/// what the person sends an assistant reaches a third-party model provider.
public enum AIProviderConsentChoice: String, Equatable, Sendable {
    /// Allow: assistant chats, Share and Forward reach assistants.
    case allowed
    /// Not now: person-to-person chat keeps working; assistant chats show the
    /// question in place of the composer until the person allows.
    case declined
}

/// The choice is per account and kept on this device. The platform has no
/// endpoint that records it and the desktop asks nothing comparable, so
/// there is no account-side record to mirror (inventory:
/// `docs/plans/rel-b2-ai-consent-privacy.md`). It survives sign-out, so
/// signing the same account back in never asks again; another account on the
/// same phone gets its own question. The key holds a digest of the Matrix user
/// ID, not the ID itself.
public final class AIProviderConsentStore {
    public static let keyPrefix = "com.atum.mobile.ai-provider-consent.v1."

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Nil until the person answers. An unreadable value reads as unanswered,
    /// never as Allow.
    public func choice(accountID: String) -> AIProviderConsentChoice? {
        guard !accountID.isEmpty, let raw = defaults.string(forKey: Self.key(accountID: accountID)) else {
            return nil
        }
        return AIProviderConsentChoice(rawValue: raw)
    }

    public func record(_ choice: AIProviderConsentChoice, accountID: String) {
        guard !accountID.isEmpty else { return }
        defaults.set(choice.rawValue, forKey: Self.key(accountID: accountID))
    }

    public static func key(accountID: String) -> String {
        let seed = Data(("atum-ai-provider-consent-v1\0" + accountID).utf8)
        let hex = SHA256.hash(data: seed).map { String(format: "%02x", $0) }.joined()
        return keyPrefix + String(hex.prefix(32))
    }
}

/// Where the choice applies. Pure, so the sign-in, chat, Share and Forward
/// paths share one rule.
public enum AIProviderConsentPolicy {
    /// The one question after sign-in succeeds: only while the account has no
    /// recorded answer, and never twice in one app session (a dismissal that
    /// recorded nothing waits for the next launch instead of re-presenting).
    public static func promptsAfterSignIn(_ choice: AIProviderConsentChoice?,
                                          dismissedThisSession: Bool) -> Bool {
        choice == nil && !dismissedThisSession
    }

    /// Content may reach an assistant only after Allow.
    public static func allowsAssistantContent(_ choice: AIProviderConsentChoice?) -> Bool {
        choice == .allowed
    }

    /// Forward: an own assistant is no destination until Allow. Forwarding
    /// out of an assistant chat (the source scope) is unchanged.
    public static func forwardScope(_ scope: ForwardRoomScope, destination: Bool,
                                    choice: AIProviderConsentChoice?) -> ForwardRoomScope {
        guard destination, scope == .ownAssistant, !allowsAssistantContent(choice) else { return scope }
        return .unavailable
    }
}
