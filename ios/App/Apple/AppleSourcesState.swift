import AtumChat
import Foundation
import Observation
import OSLog

// REQ-APPLE-INTEGRATIONS-01 Wave 3: the observable Apple-sources model the
// Settings rows (S4u, `AccountConnectionsSection.swift`) read and drive
// (audit F4 §3.1). This is a frozen seam: S4u reads `rows`, `isFeatureEnabled`
// and `isBound`, and calls `setSwitch`, `recordNotNow` and
// `refreshAuthorization`; it never touches the bridge.
//
// - Policy (switches default off, 30-day "Not now", prompt authority, origin
//   hint list) is `AppleSourcesPolicy` in AtumChat; this class persists it
//   per account and device and combines it with the live OS grant.
// - The file is `sources-state.json` in the account's protected folder
//   (`AppleProtectedFile`), app container only, never the App Group.
// - `purge()` on sign-out and account deletion returns every row to off.

@MainActor
@Observable
final class AppleSourcesState {
    private struct Envelope: Codable {
        var v: Int
        var policy: AppleSourcesPolicy
    }

    private static let log = Logger(subsystem: "com.atum.mobile", category: "apple-sources")

    /// One state per source; every row reads `off` until an account binds.
    private(set) var rows: [AppleSource: AppleSourceUIState] = AppleSourcesState.allOff
    /// The OS grants as last read (`refreshAuthorization`).
    private(set) var authorizations: [AppleSource: AppleSourceAuthorization] = [:]
    private(set) var isBound = false
    /// False by default in public Release builds; flips dynamically for
    /// `Atum Internal` TestFlight accounts with `betaFeatures == true` (or in
    /// Debug with `-AtumAppleSourcesBridge YES`).
    private(set) var isFeatureEnabled: Bool

    @ObservationIgnored private(set) var policy: AppleSourcesPolicy?
    @ObservationIgnored private let service: any AppleSourcesProviding
    @ObservationIgnored private let directory: URL?
    @ObservationIgnored private var file: URL?
    @ObservationIgnored private let now: @MainActor () -> Date
    /// The bridge's authorization fence: told synchronously whenever a
    /// switch changes, so a switch turned off reaches a write already
    /// waiting for the service (Sol R1 P1 #1).
    @ObservationIgnored private let fence: AppleRequestFence?

    private static let allOff = Dictionary(uniqueKeysWithValues: AppleSource.allCases.map { ($0, AppleSourceUIState.off) })

    /// No request is waiting (a Settings tap in the foreground): nothing fences the OS dialog.
    nonisolated static let unfenced: AppleRequestAuthorization = { nil }

    init(service: any AppleSourcesProviding, directory: URL? = nil,
         isFeatureEnabled: Bool = AppleSourcesFeatureFlag.isEnabled, now: @escaping @MainActor () -> Date = { Date() },
         fence: AppleRequestFence? = nil) {
        self.service = service
        self.directory = directory
        self.isFeatureEnabled = isFeatureEnabled
        self.now = now
        self.fence = fence
    }

    func setFeatureEnabled(_ enabled: Bool) {
        guard isFeatureEnabled != enabled else { return }
        isFeatureEnabled = enabled
    }

    func state(for source: AppleSource) -> AppleSourceUIState {
        rows[source] ?? .off
    }

    /// Whether the contextual card for this source is in its "Not now" window.
    func isSuppressed(_ source: AppleSource) -> Bool {
        policy?.isSuppressed(source, now: now()) ?? false
    }

    // MARK: Account binding

    /// Loads (or starts) this account's switches on this device. A file left
    /// by another device ID of the same account starts fresh: switches are
    /// per account and per device.
    func bind(accountID: String, deviceID: String) {
        guard policy?.accountID != accountID || policy?.deviceID != deviceID else {
            syncFence()
            refreshAuthorization()
            return
        }
        var loaded = AppleSourcesPolicy(accountID: accountID, deviceID: deviceID)
        if let root = try? directory ?? AppleProtectedFile.defaultDirectory() {
            let file = AppleWriteLedgerStore.folder(accountID: accountID, directory: root)
                .appendingPathComponent("sources-state.json")
            self.file = file
            if let data = try? AppleProtectedFile.read(file),
               let envelope = try? JSONDecoder().decode(Envelope.self, from: data), envelope.v == 1,
               envelope.policy.accountID == accountID, envelope.policy.deviceID == deviceID {
                loaded = envelope.policy
            }
        } else {
            file = nil
        }
        policy = loaded
        isBound = true
        syncFence()
        refreshAuthorization()
    }

    /// Sign-out or account deletion: every row back to off and the file gone.
    func purge() {
        policy?.purge()
        if let file { try? AppleProtectedFile.remove(file) }
        policy = nil
        syncFence()
        file = nil
        isBound = false
        authorizations = [:]
        rows = Self.allOff
    }

    // MARK: Settings actions

    /// The Settings row's switch, or Allow on the contextual card. Turning a
    /// source on clears its "Not now" and, when iOS has not asked yet, shows
    /// the OS dialog at that moment (plan §2.6). Returns the row's new state.
    ///
    /// - `authorize`: the request fence when a contextual Allow turns the row
    ///   on for a pending request (Sol R2 P1 #2); the service reads it on its
    ///   executor right before the OS dialog. A Settings tap has no request
    ///   and passes nothing.
    @discardableResult
    func setSwitch(_ source: AppleSource, on: Bool,
                   authorize: @escaping AppleRequestAuthorization = AppleSourcesState.unfenced) async -> AppleSourceUIState {
        guard isFeatureEnabled, isBound, policy != nil else { return .off }
        policy?.setSwitch(source, on: on)
        syncFence()
        persist()
        refreshAuthorization()
        if on, service.authorizationStatus(for: source) == .notDetermined {
            _ = await service.requestAccess(for: source, authorize: authorize)
            refreshAuthorization()
        }
        return state(for: source)
    }

    /// "Not now" on the contextual card: the switch stays off for 30 days of
    /// card suppression; the Settings row still works.
    func recordNotNow(source: AppleSource) {
        guard isBound else { return }
        policy?.recordNotNow(source, now: now())
        persist()
    }

    /// Re-reads the OS grants (never prompts). Call on foreground and before
    /// every gate decision: access can be revoked in iOS Settings at any time.
    /// When EventKit authorization transitions into `.fullAccess`, resets the
    /// underlying `EKEventStore` so newly granted calendars/reminders appear
    /// immediately.
    func refreshAuthorization() {
        let previous = authorizations
        let fresh = Dictionary(uniqueKeysWithValues: AppleSource.allCases.map {
            ($0, service.authorizationStatus(for: $0))
        })
        let gainedEventKitGrant = [AppleSource.calendar, .reminders].contains { source in
            fresh[source] == .fullAccess && previous[source] != nil && previous[source] != .fullAccess
        }
        if fresh != authorizations { authorizations = fresh }
        let next = policy.map { $0.uiStates(authorizations: fresh) } ?? Self.allOff
        if next != rows { rows = next }
        if gainedEventKitGrant {
            let service = self.service
            Task { await service.resetEventStore() }
        }
    }

    // MARK: Bridge reads

    /// Every source's state with the grants read just now, for the gate.
    func gateSources() -> [AppleSource: AppleSourceUIState] {
        refreshAuthorization()
        return rows
    }

    /// The `apple` list of the origin hint: on and authorized sources, and
    /// always `[]` while third-party AI consent is off.
    func originHintSources(aiConsentGranted: Bool) -> [AppleSource] {
        refreshAuthorization()
        return policy?.capableSources(authorizations: authorizations, aiConsentGranted: aiConsentGranted) ?? []
    }

    func originHint(roomID: String, eventID: String, nonce: String, aiConsentGranted: Bool,
                    foreground: Bool) -> AppleOriginHint? {
        refreshAuthorization()
        return policy?.originHint(roomID: roomID, eventID: eventID, nonce: nonce, authorizations: authorizations,
                                  aiConsentGranted: aiConsentGranted, foreground: foreground)
    }

    func contextualPrompt(for source: AppleSource, turnTypedOnThisPhone: Bool, sceneIsActive: Bool,
                          aiConsentGranted: Bool) -> AppleContextualPrompt {
        guard let policy else { return .none(.noPromptAuthority) }
        refreshAuthorization()
        return policy.contextualPrompt(for: source, authorization: authorizations[source] ?? .notDetermined,
                                       turnTypedOnThisPhone: turnTypedOnThisPhone, sceneIsActive: sceneIsActive,
                                       aiConsentGranted: aiConsentGranted, now: now())
    }

    private func syncFence() {
        fence?.setSwitchesOn(policy.map { policy in Set(AppleSource.allCases.filter { policy.isOn($0) }) } ?? [])
    }

    private func persist() {
        guard let policy, let file else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try AppleProtectedFile.write(try encoder.encode(Envelope(v: 1, policy: policy)), to: file)
        } catch {
            Self.log.error("Apple sources state not saved")
        }
    }
}
