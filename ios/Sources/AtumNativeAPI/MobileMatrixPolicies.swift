import Foundation

/// Small, platform-neutral policies shared by the live iOS adapter and its
/// host tests. These values are behavior contracts, not Matrix credentials or
/// SDK state.
public enum MobileMatrixVerificationPolicy {
    /// Each human-controlled leg may wait this long. The access grant must
    /// outlive both legs plus a small transport/refresh margin before a new
    /// ceremony starts; otherwise the phone can expire after the Mac accepts
    /// but before SAS symbols arrive.
    public static let phaseTimeoutSeconds: TimeInterval = 120
    public static let minimumSessionLifetimeSeconds: TimeInterval =
        (phaseTimeoutSeconds * 2) + 30

    public static func requiresRefresh(expiresAt: Date, now: Date) -> Bool {
        let remaining = expiresAt.timeIntervalSince(now)
        return !remaining.isFinite || remaining <= minimumSessionLifetimeSeconds
    }
}

public enum MobileMatrixLeasePolicy {
    /// Pinned candidate SDK lease duration and the same release margin used by
    /// its cross-process restore conformance tests.
    public static let sdkLeaseMilliseconds: Int64 = 500
    public static let reopenDelayMilliseconds: Int64 = 750
}

/// The desktop-owned global account-data preference for one app's roster
/// shortcut. Canonical event type and content come from atum-app
/// `apps/desktop/src/matrix/app-shortcuts.ts`: `io.atum.app_shortcut.<appId>`
/// (lowercased app UUID) with `{version: 1, visibility: "shown"|"hidden"}`.
/// Unknown extra fields are presentation-additive and ignored here.
public enum MobileAppShortcutPolicy {
    public enum Visibility: String, Sendable {
        case shown
        case hidden
    }

    public static let prefix = "io.atum.app_shortcut."

    /// The exact global account-data event type, or nil for a malformed app
    /// ID. The catalog decoder already normalizes valid IDs; this boundary is
    /// still closed so no caller can synthesize an arbitrary event name.
    public static func eventType(appID: String) -> String? {
        let value = appID.lowercased()
        guard value.range(of: "\\A(?:[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12})\\z",
                          options: .regularExpression) != nil else {
            return nil
        }
        return prefix + value
    }

    /// One successful read of the synchronized SDK state store. Nil content
    /// means "no event" (`absent`) only after this local session is ready and
    /// has completed its initial sync; before that point the same nil is a
    /// cache miss and callers keep the state `unknown`. Malformed content is
    /// always `unknown`, never a guessed default.
    public static func state(contentJSON: String?) -> MobileAppShortcutState {
        guard let contentJSON else { return .absent }
        struct Content: Decodable {
            let version: Int
            let visibility: String
        }
        guard let data = contentJSON.data(using: .utf8),
              let content = try? JSONDecoder().decode(Content.self, from: data),
              content.version == 1,
              let visibility = Visibility(rawValue: content.visibility) else {
            return .unknown
        }
        return visibility == .shown ? .shown : .hidden
    }

    /// Canonical v1 write body shared with the desktop. The closed enum is the
    /// only interpolated value, so this cannot become an arbitrary account-data
    /// writer.
    public static func contentJSON(visibility: Visibility) -> String {
        #"{"version":1,"visibility":"\#(visibility.rawValue)"}"#
    }
}

/// What the phone knows about the person's explicit app-shortcut choice.
/// `.absent` is only produced by a successful synchronized-store read with no
/// event after the local session is ready and has completed its initial sync.
/// `.unknown` covers pre-sync cache misses, loading, wrong-account/session
/// reads and malformed content; every consumer fails closed on it.
public enum MobileAppShortcutState: Equatable, Sendable {
    case unknown
    case absent
    case shown
    case hidden
}

/// One fenced refresh pass of the explicit app-shortcut preferences. The
/// pinned SDK exposes only a synchronized state-store read, not a network
/// fetch or a custom-event observer, so a nil result before this local
/// session has completed its initial sync is a cache miss, not proof of
/// absence. Before that point every candidate stays `.unknown`, any previous
/// value is discarded, and no read is attempted. `isCurrent` must fence the
/// account, runtime, session and readiness that started the pass; a read that
/// loses the fence is dropped entirely instead of publishing a late result.
@MainActor
public enum MobileAppShortcutRefreshPolicy {
    public static func states(
        existing: [AppCatalogID: MobileAppShortcutState],
        candidates: [AppCatalogID],
        canReadCachedAccountData: Bool,
        read: @MainActor (AppCatalogID) async -> MobileAppShortcutState,
        isCurrent: @MainActor () -> Bool
    ) async -> [AppCatalogID: MobileAppShortcutState]? {
        let ids = Set(candidates)
        var states = existing.filter { ids.contains($0.key) }
        for id in candidates where states[id] == nil {
            states[id] = .unknown
        }
        guard canReadCachedAccountData else {
            for id in candidates {
                states[id] = .unknown
            }
            return states
        }
        for id in candidates {
            let state = await read(id)
            guard isCurrent() else { return nil }
            if states[id] != state {
                states[id] = state
            }
        }
        return states
    }
}

public enum MobileAppRosterPolicy {
    /// One row the effective server roster asks this phone to draw.
    public enum Entry: Equatable, Sendable {
        /// An available app. A bot entry still needs an existing chat to open;
        /// the phone never creates or guesses one.
        case shortcut(AppDescriptor)

        public var app: AppDescriptor {
            switch self {
            case let .shortcut(app): app
            }
        }
    }

    /// The server's effective default roster with the person's explicit
    /// Matrix account-data choice applied first:
    ///
    /// - `hidden` always removes the app row;
    /// - `shown` keeps an eligible live row even when the server default is
    ///   false;
    /// - `absent` follows effective `roster_default` (or an explicit
    ///   `m.favourite` pin on the chosen chat);
    /// - `unknown`/loading never guesses a default and removes the row.
    ///
    /// `roster_default` is the only source of default inclusion: bot
    /// identities no longer bypass it. The client's old three-entry suggestion
    /// cap is deliberately gone; the effective server default owns the set.
    /// `roster_order` and then the app UUID order the rows. Consumed app rows
    /// are excluded exactly as before.
    public static func entries(
        from apps: [AppDescriptor],
        excluding consumed: Set<AppCatalogID> = [],
        pinned: Set<AppCatalogID> = [],
        shortcuts: [AppCatalogID: MobileAppShortcutState] = [:]
    ) -> [Entry] {
        let sorted = apps.sorted { left, right in
            left.rosterOrder == right.rosterOrder
                ? left.appID.rawValue < right.appID.rawValue
                : left.rosterOrder < right.rosterOrder
        }
        return sorted.compactMap { app in
            guard !consumed.contains(app.appID) else { return nil }
            let preference = shortcuts[app.appID] ?? .unknown
            let includeByDefault = app.rosterDefault || pinned.contains(app.appID)
            switch preference {
            case .hidden, .unknown:
                return nil
            case .shown:
                return entry(for: app)
            case .absent:
                guard includeByDefault else { return nil }
                return entry(for: app)
            }
        }
    }

    /// A catalog entry is eligible for a row only when it has a real
    /// presentation surface. A coming-soon entry is unavailable and never
    /// draws a row (owner, 30 Nov 2026: no coming-soon placeholders, matching
    /// desktop); an available app still cannot claim a surface it lacks.
    private static func entry(for app: AppDescriptor) -> Entry? {
        switch app.effectiveRosterState {
        case .comingSoon:
            return nil
        case .available:
            if app.bot != nil {
                guard app.availability == .available else { return nil }
                return .shortcut(app)
            }
            guard app.availability == .available,
                  app.hasSurface || app.matrixRoomContext == .addressedOnly else {
                return nil
            }
            return .shortcut(app)
        }
    }

    public static func defaultRows(
        from apps: [AppDescriptor],
        excluding consumed: Set<AppCatalogID> = [],
        pinned: Set<AppCatalogID> = [],
        shortcuts: [AppCatalogID: MobileAppShortcutState] = [:]
    ) -> [AppDescriptor] {
        entries(from: apps, excluding: consumed, pinned: pinned, shortcuts: shortcuts).map(\.app)
    }
}

/// Closed log codes for the recovery-key step that decide what the owner sees.
public enum MobileRecoveryKeyFailureCode: String, Sendable, CaseIterable {
    /// The text is not shaped like a recovery key.
    case keyFormatInvalid = "sdk_recovery_key_invalid"
    /// The SDK's secret storage rejected the key: it is not this account's key.
    case keyRejected = "sdk_recovery_secret_storage"
    /// The key was accepted and saved; the phone is still opening old messages.
    case acceptedStillRestoring = "sdk_recovery_not_ready"
}

/// What the optional "restore messages" sheet shows after the owner's key
/// attempt fails. Only a key the SDK rejected is called a wrong key; an
/// accepted key that is still restoring is never reported as a failure; every
/// other error is a plain "try again" with the key field kept.
public enum MobileManualRecoveryKeyPolicy {
    public enum Presentation: Equatable, Sendable {
        case retryKey
        case stillRestoring
        case genericRetry
    }

    /// How long "restoring" stays after an accepted key before the sheet
    /// returns to its normal state.
    public static let pendingWaitSeconds: TimeInterval = 60

    public static func presentation(forFailureCode code: String) -> Presentation {
        switch MobileRecoveryKeyFailureCode(rawValue: code) {
        case .keyFormatInvalid, .keyRejected: .retryKey
        case .acceptedStillRestoring: .stillRestoring
        case nil: .genericRetry
        }
    }
}
