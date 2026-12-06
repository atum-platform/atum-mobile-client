import Foundation

/// Desktop #190's Work startup hold for the composer's model chip
/// (`model-picker.tsx` `chipUnknown`, `src/app/work/store.ts`
/// `useWorkPlansSettled`, owner 2026-11-29: "the launch showed the old default
/// and then plan errors").
///
/// Until a Work assistant's first plan read has landed, the chip names
/// nothing and warns of nothing: any name would be a guess, and a plan read
/// made before Work is up says every plan is off. It pulses instead. A pick
/// in flight still names itself. A failed read counts as landed (the chip
/// falls back as before), and the hold never outlasts desktop's 60 s grace
/// (`WORK_PLANS_GRACE_MS`), so the chip is never left blank.
///
/// The phone has no embedded Work host, so "starting" is the remote first
/// read: once one has landed for an assistant in this app session, later
/// chips for it (re-opening the chat) show the last real face at once, as
/// desktop's shared `$agentPlans` entry does.
public enum WorkStartupHold {
    /// Bounded cold-start grace when no durable cached face exists (down from 60 s).
    public static let grace: Duration = .seconds(4)

    /// True while the chip draws the pulsing bar instead of a face.
    /// A durable cached face (`hasCachedFace`) ends the hold immediately (0 s).
    public static func holdsChip(expectsWork: Bool, picked: Bool, firstReadLanded: Bool,
                                 graceOver: Bool, hasCachedFace: Bool = false) -> Bool {
        expectsWork && !picked && !hasCachedFace && !firstReadLanded && !graceOver
    }
}

/// The assistants whose first Work plan read has landed in this app session
/// (desktop's window-wide `$agentPlans` store). Keys are opaque scope strings
/// (account and agent principal); nothing persists across launches, so a cold
/// start holds again, as desktop's launch does.
@MainActor
public final class WorkStartupReads {
    public static let shared = WorkStartupReads()

    private var landed: Set<String> = []

    public init() {}

    public func hasLanded(_ key: String?) -> Bool {
        guard let key else { return false }
        return landed.contains(key)
    }

    public func markLanded(_ key: String?) {
        guard let key else { return }
        landed.insert(key)
    }

    /// Sign-out or an account switch: the next account's chips hold again.
    public func reset() { landed.removeAll() }
}
