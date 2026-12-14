import Foundation

/// `REQ-CONTACTS-AUTO-SIGNUP-01` `M2` (OD-4, W5): the single-contact picker's
/// pure rules. No Contacts framework, no SwiftUI, no wire types.
///
/// Privacy invariants (plan §5, §10.2 P1/P2):
/// - Exactly one person, and only the one email the person chose, leaves the
///   system picker. Nothing else from the address book is read or kept.
/// - The email goes to the existing exact lookup only; a miss is one neutral
///   answer whatever the reason (unknown, hidden, locked, ambiguous, ignored).
public enum ContactsDiscoveryPicker {
    public typealias Key = ContactsDiscoveryReachPendingCopy.Key

    /// RFC 5321 path limit.
    public static let maximumEmailLength = 254
    public static let maximumLocalPartLength = 64

    /// The email as the exact lookup takes it: trimmed, lowercased, one `@`,
    /// a non-empty local part, a dotted domain, and no whitespace or control
    /// characters. Anything else is nil (never sent).
    public static func normalizedEmail(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maximumEmailLength else { return nil }
        guard !trimmed.unicodeScalars.contains(where: { scalar in
            CharacterSet.whitespacesAndNewlines.contains(scalar) || CharacterSet.controlCharacters.contains(scalar)
        }) else { return nil }
        let parts = trimmed.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let local = parts[0]
        let domain = parts[1]
        guard !local.isEmpty, local.count <= maximumLocalPartLength,
              domain.contains("."), !domain.hasPrefix("."), !domain.hasSuffix("."),
              !domain.contains("..") else { return nil }
        let email = trimmed.lowercased()
        return email.utf16.count <= maximumEmailLength ? email : nil
    }

    /// What one pick yields.
    public enum Pick: Equatable, Sendable {
        /// The one email to look up.
        case email(String)
        /// The person has no usable email: say so, never search.
        case noEmail
        /// More than one distinct email reached the app without the person
        /// choosing one. Never guessed and never searched.
        case ambiguous
    }

    /// A whole contact was returned (the picker lets a contact with at most one
    /// email return directly): its emails, normalized and de-duplicated.
    public static func pick(contactEmails: [String]) -> Pick {
        var seen: [String] = []
        for raw in contactEmails {
            guard let email = normalizedEmail(raw), !seen.contains(email) else { continue }
            seen.append(email)
        }
        switch seen.count {
        case 0: return .noEmail
        case 1: return .email(seen[0])
        default: return .ambiguous
        }
    }

    /// The person chose one email property on the contact's card.
    public static func pick(selectedEmail: String) -> Pick {
        normalizedEmail(selectedEmail).map(Pick.email) ?? .noEmail
    }

    /// The lookup's state after a pick.
    public enum LookupPhase: Equatable, Sendable {
        case searching
        /// At least one Atum person matched the exact email.
        case hit
        /// One neutral answer for unknown, hidden, locked, ambiguous and ignored.
        case miss
        /// Search failed (transport, 503).
        case unavailable
        case noEmail
        /// `CNContactPickerViewController` is unavailable on this device.
        case pickerUnavailable
    }

    /// `nil` results are a failed search; an empty list is the neutral miss.
    public static func phase(resultCount: Int?) -> LookupPhase {
        guard let resultCount else { return .unavailable }
        return resultCount > 0 ? .hit : .miss
    }

    /// The locked words for each phase (title, body). Zero-enumeration-leak:
    /// `miss` never says why.
    public struct PhaseCopy: Equatable, Sendable {
        public let title: Key?
        public let body: Key?
    }

    public static func copy(for phase: LookupPhase) -> PhaseCopy {
        switch phase {
        case .searching: return PhaseCopy(title: nil, body: .pickerSearching)
        case .hit: return PhaseCopy(title: .pickerHitTitle, body: nil)
        case .miss: return PhaseCopy(title: .lookupNeutralMissTitle, body: .lookupNeutralMissBody)
        case .unavailable: return PhaseCopy(title: nil, body: .lookupServiceUnavailable)
        case .noEmail: return PhaseCopy(title: nil, body: .pickerNoEmailNotice)
        case .pickerUnavailable: return PhaseCopy(title: nil, body: .pickerUnavailableFallback)
        }
    }
}

// MARK: - Owner settings helpers (W4 `M3b`)

public extension AssistantReachabilityPresentation {
    /// The assistant card's "Who can message this assistant" row. Fail-closed:
    /// hidden when the route is off (`404`/`403`), and hidden while nothing
    /// authoritative has loaded (never claims a state it has not read). A
    /// `503` before the first read shows the row so the sheet's calm retry
    /// banner is reachable; a transport failure with no snapshot stays hidden.
    static func entryVisible(status: LoadStatus, hasPolicy: Bool) -> Bool {
        switch status {
        case .disabled, .idle: return false
        case .loaded: return hasPolicy
        case .unavailable: return true
        case .loading, .failed: return hasPolicy
        }
    }

    /// The person card's "Assistant access" block: shown only with a loaded
    /// policy whose contact reach is active, or for a person already blocked
    /// (so Unblock stays reachable after reach is turned off).
    static func personCardReachVisible(status: LoadStatus, policy: PolicySnapshot?, isBlocked: Bool) -> Bool {
        guard status != .disabled, let policy else { return false }
        return isBlocked || policy.effectiveContactsReach
    }

    /// The owner's limit as typed (`0.5`, `0.50`, `10`, `US$1.25`, `$3`) in
    /// micro-USD, without floating point. Nil for anything else, a negative
    /// value, or more than six decimal places.
    static func parseUSDToMicro(_ text: String) -> Int64? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["US$", "us$", "$"] where value.hasPrefix(prefix) {
            value = String(value.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        value = value.replacingOccurrences(of: ",", with: ".")
        guard !value.isEmpty else { return nil }
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }
        let wholeText = parts[0].isEmpty ? "0" : String(parts[0])
        let fractionText = parts.count == 2 ? String(parts[1]) : ""
        guard wholeText.allSatisfy(\.isASCIIDigit), fractionText.allSatisfy(\.isASCIIDigit),
              fractionText.count <= 6, wholeText.count <= 9,
              !(parts.count == 2 && parts[0].isEmpty && fractionText.isEmpty),
              let whole = Int64(wholeText) else { return nil }
        let padded = fractionText + String(repeating: "0", count: 6 - fractionText.count)
        guard let fraction = Int64(padded) else { return nil }
        return whole * 1_000_000 + fraction
    }

    /// The amount as the field shows it (`0.50`, `10`), i.e. `formatMicroUSD`
    /// without its `US$` prefix.
    static func editableUSD(_ microUsd: Int64) -> String {
        let formatted = formatMicroUSD(microUsd)
        return formatted.hasPrefix("US$") ? String(formatted.dropFirst(3)) : formatted
    }

    /// Client-side check before saving contact limits: the locked line for a
    /// per-contact limit above the monthly total, or a total below what is
    /// already reserved this month. Nil when the server may decide.
    static func limitsDraftError(contactCapMicroUsd: Int64, monthlyBudgetMicroUsd: Int64,
                                 allocatedMicroUsd: Int64) -> CopyLine? {
        if contactCapMicroUsd > monthlyBudgetMicroUsd { return CopyLine(.reachErrorCapAboveBudget) }
        if monthlyBudgetMicroUsd < allocatedMicroUsd {
            return CopyLine(.reachErrorBudgetBelowAllocated, arguments: [.text(formatMicroUSD(allocatedMicroUsd))])
        }
        return nil
    }
}

/// One outside visitor's row is keyed by its session id (sheets present by item).
extension AssistantReachabilityPresentation.StrangerItem: Identifiable {}

private extension Character {
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}
