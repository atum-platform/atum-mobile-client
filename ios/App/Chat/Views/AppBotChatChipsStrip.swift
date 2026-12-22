import AtumChat
import AtumNativeAPI
import SwiftUI

// Bot API 1.3 composer nudge chips (`atum.chat-chips/1`). A row of the app
// bot's suggestions directly above the composer, in a plain (unencrypted),
// verified one-to-one app bot chat only. App-agnostic: the chips, their
// labels and their routes are the app's own; the gate is the app's own
// manifest (`AppBotChatChipsRouteGate`). Separate from `ComposerChipRow`
// (the reply/edit chip), which it never changes.
//
// iOS boundary: `url` chips never show; a `route` chip opens only the app's
// signed route launch for a declared non-commerce route, with no URL
// fallback; a `reply` chip fills the draft and sends nothing.

/// Everything the chat needs to read and draw this app chat's chips.
/// Built by `LiveAppModel.appBotChatChipsContext(roomID:)`.
struct AppBotChatChipsContext: Equatable {
    let scope: AppBotChatChipsController.Scope
    /// The catalog bot the chat must be a confirmed one-to-one chat with.
    let botUserID: String
    let gate: AppBotChatChipsRouteGate
    let starters: [AppStarterChip]
    let controller: AppBotChatChipsController

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.scope == rhs.scope && lhs.botUserID == rhs.botUserID && lhs.gate == rhs.gate
            && lhs.starters == rhs.starters && lhs.controller === rhs.controller
    }
}

extension EnvironmentValues {
    @Entry var appBotChatChips: AppBotChatChipsContext? = nil
}

/// Invisible leaf sibling outside `ChatComposer` so chips lifecycle hooks never
/// subscribe the composer or `ComposerTextEditor` to timeline updates. Observes
/// only `store.latestChatChipsBotRowID` (change-only mirror, never `snapshot`),
/// room-evidence facts, and `io.atum.chat_chips` signals. A failed read
/// (offline, 503) leaves the chat as it was; cached chips stay on screen while
/// a read is in flight.
struct AppBotChatChipsLifecycleHost: View {
    let context: AppBotChatChipsContext
    let store: LiveConversationStore

    @Environment(\.scenePhase) private var scenePhase

    /// Whether the open chat's cached chips must go: the store disproved
    /// the room, or the cache verified it with another bot.
    private struct DropCheck: Equatable {
        let scope: AppBotChatChipsController.Scope
        let drop: Bool
    }

    private var evidence: AppBotChatChipsPolicy.RoomEvidence {
        store.chatChipsRoomEvidence(expectedBotUserID: context.botUserID)
    }

    private var eligibleScope: AppBotChatChipsController.Scope? {
        guard evidence == .verified,
              AppBotChatChipsPolicy.fetchEligible(
                  verifiedOneToOneAppBot: store.chatChipsBotUserID == context.botUserID,
                  roomIsEncrypted: store.roomIsEncrypted) else { return nil }
        return context.scope
    }

    private var dropCheck: DropCheck {
        let cachedBot = context.controller.verifiedBots[context.scope]
        return DropCheck(scope: context.scope,
                         drop: evidence == .disproven || (cachedBot != nil && cachedBot != context.botUserID))
    }

    var body: some View {
        let scope = eligibleScope
        let controller = context.controller
        let botUserID = context.botUserID
        // The app bot's highest chips signal, held by the store from before
        // the room was verified (`AppBotChatChipsSignalLedger`).
        let heldSignal = store.chatChipsSignalRevision(from: botUserID)
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: scope) {
                guard let scope else { return }
                // Verified live: remember it (with the chips, on disk) so the
                // next open renders at once, then read quietly.
                controller.confirmRoom(scope, botUserID: botUserID)
                await controller.refresh(scope)
                // Replay a signal heard while the room was still being
                // verified, or while that first read was in flight.
                if !Task.isCancelled, let held = store.chatChipsSignalRevision(from: botUserID) {
                    controller.noteSignal(scope, revision: held)
                }
            }
            .onChange(of: dropCheck, initial: true) { _, check in
                guard check.drop else { return }
                controller.forgetRoom(check.scope)
            }
            .onChange(of: heldSignal) { _, revision in
                guard let revision, let scope else { return }
                controller.noteSignal(scope, revision: revision)
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active, let scope else { return }
                Task { @MainActor in
                    await controller.refresh(scope)
                    await controller.reconcilePendingDismissals()
                }
            }
            .onChange(of: store.latestChatChipsBotRowID) { old, new in
                guard let new, new != old, let scope else { return }
                controller.scheduleRefresh(scope)
            }
    }
}

/// The strip itself. Hidden while the composer is busy with something else
/// (a reply or edit, a draft, attachments, dictation or a voice note) and
/// whenever the room is not a plain verified one-to-one app bot chat
/// (`AppBotChatChipsPolicy.stripVisible`).
struct AppBotChatChipsStrip: View {
    let context: AppBotChatChipsContext
    let store: LiveConversationStore
    let design: LiveDesign
    let facts: AppBotChatChipsPolicy.StripFacts

    @Environment(\.colorScheme) private var scheme
    @Environment(\.appBotPresentation) private var appBot
    @Environment(\.appBotPresenter) private var presenter
    /// On a look's ground every chip colour is
    /// the look's (`LookChipColors`); without one the Kit chip draws.
    @Environment(\.chatLook) private var look
    /// Bumped once by the single one-shot expiry timer when the earliest
    /// visible dynamic chip expires (zero periodic wakeups).
    @State private var expiryTick: UInt64 = 0

    var body: some View {
        let _ = expiryTick
        if AppBotChatChipsPolicy.stripVisible(facts) {
            let nowMs = Int64((Date().timeIntervalSince1970 * 1000).rounded(.down))
            let state = context.controller.state(for: context.scope)
            let chips = visibleChips(state: state, nowMs: nowMs)
            let nextExpiry = Self.nextExpiryMs(response: state?.response, hidden: state?.hidden ?? [],
                                               gate: context.gate, nowMs: nowMs)
            Group {
                if !chips.isEmpty {
                    strip(chips)
                }
            }
            // Expired chips leave on their own via one-shot sleep to the
            // earliest visible expiry; cancelled automatically on empty,
            // change, or disappear.
            .task(id: nextExpiry) {
                guard let nextExpiry else { return }
                let currentMs = Int64((Date().timeIntervalSince1970 * 1000).rounded(.down))
                let waitMs = max(0, nextExpiry - currentMs) + 1
                try? await Task.sleep(for: .milliseconds(waitMs))
                guard !Task.isCancelled else { return }
                expiryTick &+= 1
            }
        }
    }

    /// Earliest `expiresAt` (epoch ms) among currently visible dynamic chips,
    /// or `nil` when none have an expiry (empty or starter chips only).
    static func nextExpiryMs(response: AppBotChatChipsResponse?,
                             hidden: Set<String>,
                             gate: AppBotChatChipsRouteGate,
                             nowMs: Int64) -> Int64? {
        guard let response else { return nil }
        var earliest: Int64?
        var visibleCount = 0
        for chip in response.chips where chip.expiresAt > nowMs && !hidden.contains(chip.instanceID) {
            switch chip.kind {
            case .url:
                continue
            case let .route(routeID, _):
                guard gate.allows(routeID) else { continue }
            case .reply:
                break
            }
            earliest = earliest.map { min($0, chip.expiresAt) } ?? chip.expiresAt
            visibleCount += 1
            if visibleCount == AppBotChatChipsContract.maximumChips { break }
        }
        return earliest
    }

    private func visibleChips(state: AppBotChatChipsController.RoomState?, nowMs: Int64) -> [AppBotChatChipDisplay] {
        return AppBotChatChipsPolicy.chips(
            response: state?.response, hidden: state?.hidden ?? [], starters: context.starters,
            hasUserMessages: !store.confirmedZeroOwnMessages, gate: context.gate,
            nowMs: nowMs, locale: design.locale)
    }

    private func strip(_ chips: [AppBotChatChipDisplay]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: design.kit.space(.s2)) {
                ForEach(chips) { chip in
                    chipView(chip)
                }
            }
            .padding(.horizontal, design.kit.space(.s1))
            .padding(.vertical, 1) // design-lint: allow: 1 pt hairline inset so capsule stroke is not clipped by horizontal ScrollView
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(AppBotChatChipsCopy.stripLabel(locale: design.locale))
        .accessibilityIdentifier("composer.chatChips")
        .transition(.opacity)
    }

    private func chipView(_ chip: AppBotChatChipDisplay) -> some View {
        let lookColors = look.flatMap { LookChipColors.resolve(chip.tone, look: $0) }
        return HStack(spacing: 0) {
            Button {
                perform(chip)
            } label: {
                HStack(spacing: design.kit.space(.s2)) {
                    if let icon = chip.icon {
                        Image(AppPanelGlyph.asset(icon, design: design))
                            .resizable()
                            .scaledToFit()
                            .frame(width: 14, height: 14)
                            .accessibilityHidden(true)
                    }
                    Text(verbatim: chip.label)
                        .font(.subheadline)
                        .lineLimit(1)
                }
                .foregroundStyle(lookColors.map { Color(lookHex: $0.ink) }
                    ?? design.color(chip.tone == .subtle ? "soft" : "ink", scheme: scheme))
                .padding(.leading, design.kit.space(.s3))
                .padding(.trailing, chip.dismissInstanceID == nil ? design.kit.space(.s3) : design.kit.space(.s1))
                .frame(minHeight: 36)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("composer.chatChips.\(chip.id)")
            if let instanceID = chip.dismissInstanceID {
                Button {
                    let controller = context.controller
                    let scope = context.scope
                    Task { @MainActor in await controller.dismiss(scope, instanceID: instanceID) }
                } label: {
                    Image(design.symbol("X"))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(lookColors.map { Color(lookHex: $0.ink) }
                            ?? design.color("muted", scheme: scheme))
                        .frame(width: 30, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(AppBotChatChipsCopy.dismissLabel(locale: design.locale))
                .accessibilityIdentifier("composer.chatChips.\(chip.id).dismiss")
                .padding(.trailing, design.kit.space(.s1))
            }
        }
        .background { if let lookColors { lookEdge(lookColors) } }
        .overlay {
            if lookColors == nil {
                Capsule().strokeBorder(design.color(chip.tone == .accent ? "ink" : "frame", scheme: scheme),
                                       lineWidth: 1)
            }
        }
    }

    /// A look chip's fill, border and corner (`LookChipColors`).
    private func lookEdge(_ colors: LookChipColors) -> some View {
        let shape = RoundedRectangle(cornerRadius: ChatBubbleLook.radius(colors.corner ?? .full, design.kit),
                                     style: .continuous)
        return shape.fill(colors.fill.map { Color(lookHex: $0) } ?? .clear)
            .overlay { shape.strokeBorder(colors.border.map { Color(lookHex: $0) } ?? .clear, lineWidth: 1) }
    }

    /// Re-judged at the tap: a reply only fills an empty draft; a route
    /// only opens through the app's signed launch, for this chat's own app.
    private func perform(_ chip: AppBotChatChipDisplay) {
        guard AppBotChatChipsPolicy.stripVisible(facts) else { return }
        switch chip.action {
        case let .fillDraft(text):
            guard store.draft.isEmpty else { return }
            store.pickStarter(text)
        case let .openRoute(routeID, startParam):
            guard context.gate.allows(routeID), let appBot, appBot.botUserID == context.botUserID,
                  appBot.slug == context.scope.slug else { return }
            _ = presenter?.openRouteWithStartParam(appBot, routeID, startParam)
        }
    }
}
