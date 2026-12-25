import AtumChat
import AtumNativeAPI
import SwiftUI

/// The owner's Mac priority: which of their Macs the assistants try first.
/// One section, mounted on Settings › Devices & Macs and on its own page
/// (`WorkMacPriorityPage`). Its list needs `workMacPriority(_:design:)`.
///
/// Everything shown comes from `WorkRelayPriorityStore`: "Automatic" only
/// after a verified read, and a failed read replaces the list.
struct WorkMacPrioritySection: View {
    let design: LiveDesign
    let store: WorkRelayPriorityStore
    /// The one Mac this page's assistant is pinned to; nil outside an assistant.
    var pin: WorkRelayPriorityStore.Pin?

    @Environment(\.colorScheme) private var scheme

    private var kit: AtumKit { design.kit }

    var body: some View {
        Section {
            content
        } header: {
            Text(verbatim: text(.prioritySectionTitle))
                .accessibilityIdentifier("work.priority.title")
        } footer: {
            if store.phase == .loaded, !store.hasNoMacs {
                Text(verbatim: text(.priorityHelpLine))
                    .font(kit.font(.caption))
                    .foregroundStyle(kit.color(.ink3, scheme: scheme))
                    .textCase(nil)
            }
        }
        .listRowBackground(kit.color(.surface, scheme: scheme))
    }

    @ViewBuilder private var content: some View {
        switch store.phase {
        case .idle, .loading:
            waitRow(.priorityLoading)
        case .readFailed:
            notice(.priorityErrorRead, tone: .danger, retry: { Task { await store.load() } })
        case .denied:
            notice(.priorityDenied, tone: .neutral)
        case .loaded:
            if store.hasNoMacs {
                AtumNotice(glyph: .laptop, title: text(.priorityEmptyTitle), message: text(.priorityEmptyBody))
                    .accessibilityIdentifier("work.priority.empty")
            } else {
                loaded
            }
        }
    }

    @ViewBuilder private var loaded: some View {
        if let pin {
            AtumNotice(glyph: .info, title: pin.macName.map { text(.priorityExclusivePinBanner, $0) }
                       ?? text(.priorityExclusivePinBannerUnnamed))
                .accessibilityIdentifier("work.priority.pin")
        }
        if store.isAutomatic {
            VStack(alignment: .leading, spacing: kit.space(.s1)) {
                Text(verbatim: text(.priorityAutomatic))
                    .font(kit.font(.bodyStrong))
                    .foregroundStyle(kit.color(.ink, scheme: scheme))
                Text(verbatim: text(.priorityAutomaticDescription))
                    .font(kit.font(.callout))
                    .foregroundStyle(kit.color(.ink2, scheme: scheme))
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("work.priority.automatic")
        }
        let listed = store.listedRows
        ForEach(listed) { row in
            WorkMacPriorityRowView(design: design, store: store, row: row)
                .moveDisabled(store.isSaving || listed.count < 2)
        }
        .onMove { store.move(fromOffsets: $0, toOffset: $1) }
        if store.showsPartialNote {
            Text(verbatim: text(.priorityPartialNote))
                .font(kit.font(.caption))
                .foregroundStyle(kit.color(.ink3, scheme: scheme))
                .accessibilityIdentifier("work.priority.partial")
        }
        ForEach(store.unlistedRows) { row in
            WorkMacPriorityRowView(design: design, store: store, row: row)
        }
        if !listed.isEmpty {
            Button(text(.priorityResetToAutomatic)) { store.resetToAutomatic() }
                .buttonStyle(.atumSecondary)
                .disabled(store.isSaving)
                .accessibilityIdentifier("work.priority.reset")
        }
        status
    }

    /// What the last save is doing or did.
    @ViewBuilder private var status: some View {
        if store.isSaving {
            waitRow(.prioritySaving)
        } else {
            switch store.notice {
            case .savedPendingSync:
                notice(.prioritySavedPendingSync, tone: .neutral, glyph: .checkCircle)
            case .conflict:
                notice(.priorityConflict, tone: .warning)
            case .writeFailed:
                notice(.priorityErrorWrite, tone: .danger, retry: { store.retrySave() })
            case nil:
                EmptyView()
            }
        }
    }

    private func waitRow(_ key: MultiMacCopy.Key) -> some View {
        HStack(spacing: kit.space(.s2)) {
            ProgressView()
                .controlSize(.small)
                .accessibilityHidden(true)
            Text(verbatim: text(key))
                .font(kit.font(.callout))
                .foregroundStyle(kit.color(.ink2, scheme: scheme))
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(key.rawValue)
    }

    @ViewBuilder
    private func notice(_ key: MultiMacCopy.Key, tone: AtumNoticeTone, glyph: AtumGlyph = .alertCircle,
                        retry: (() -> Void)? = nil) -> some View {
        AtumNotice(glyph: glyph, title: text(key), tone: tone)
            .accessibilityIdentifier(key.rawValue)
        if let retry {
            Button(text(.priorityRetry), action: retry)
                .buttonStyle(.atumSecondary)
                .accessibilityIdentifier("work.priority.retry")
        }
    }

    private func text(_ key: MultiMacCopy.Key, _ macName: String? = nil) -> String {
        MultiMacText.text(design, key, macName: macName)
    }
}

/// One Mac: its rank, name, what is known about it, and its controls. The row
/// drags anywhere; the buttons and the handle's adjustable action do the same
/// without a drag.
private struct WorkMacPriorityRowView: View {
    let design: LiveDesign
    let store: WorkRelayPriorityStore
    let row: WorkMacPriorityRow

    @Environment(\.colorScheme) private var scheme

    private var kit: AtumKit { design.kit }
    /// A Mac this account has no readable name for is still never shown by ID.
    private var name: String { row.name ?? WorkCopyResolver(design: design).pending(.executionBadgeMac) }

    var body: some View {
        VStack(alignment: .leading, spacing: kit.space(.s1)) {
            HStack(spacing: kit.space(.s2)) {
                if let rank = row.rank { handle(rank) }
                Text(verbatim: name)
                    .font(kit.font(.bodyStrong))
                    .foregroundStyle(kit.color(.ink, scheme: scheme))
                    .frame(maxWidth: .infinity, alignment: .leading)
                if row.rank != nil {
                    control(AtumGlyph.close.rawValue, .priorityRemoveA11y, id: "remove", enabled: true) {
                        store.remove(row.id)
                    }
                }
            }
            HStack(spacing: kit.space(.s2)) {
                AtumFlowLayout(spacing: kit.space(.s1)) {
                    ForEach(row.badges, id: \.self) { badge in
                        WorkStatusChip(design: design, text: text(badge), tone: tone(badge))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if row.rank != nil {
                    control("ArrowUp", .priorityMoveUpA11y, id: "up", enabled: store.canMove(row.id, by: -1)) {
                        store.move(row.id, by: -1)
                    }
                    control("ArrowDown", .priorityMoveDownA11y, id: "down", enabled: store.canMove(row.id, by: 1)) {
                        store.move(row.id, by: 1)
                    }
                } else if store.canAdd(row) {
                    // Up from "tried last" puts it at the end of the order.
                    control("ArrowUp", .priorityMoveUpA11y, id: "up", enabled: true) { store.add(row.id) }
                }
            }
            if row.companyRestricted == true {
                Text(verbatim: text(.priorityCompanyOnlyHint))
                    .font(kit.font(.caption))
                    .foregroundStyle(kit.color(.ink3, scheme: scheme))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("work.priority.mac")
    }

    private func handle(_ rank: Int) -> some View {
        HStack(spacing: kit.space(.s1)) {
            Image(design.symbol(AtumGlyph.chevronUpDown.rawValue))
                .foregroundStyle(kit.color(.ink4, scheme: scheme))
            Text(verbatim: text(.priorityRankLabel, rank: rank))
                .monospacedDigit()
                .foregroundStyle(kit.color(.ink2, scheme: scheme))
        }
        .font(kit.font(.callout))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text(.priorityDragHandleA11y, rank: rank))
        .accessibilityAdjustableAction { direction in
            guard !store.isSaving else { return }
            switch direction {
            case .increment: store.move(row.id, by: -1)
            case .decrement: store.move(row.id, by: 1)
            @unknown default: break
            }
        }
    }

    private func control(_ symbol: String, _ label: MultiMacCopy.Key, id: String, enabled: Bool,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(design.symbol(symbol))
                .font(kit.font(.callout))
                .foregroundStyle(kit.color(enabled ? .ink2 : .ink4, scheme: scheme))
                .frame(width: 44, height: 44) // design-lint: allow: minimum touch target, not spacing
                .contentShape(Rectangle())
        }
        // Borderless: each button answers for itself, not the whole row.
        .buttonStyle(.borderless)
        .disabled(!enabled || store.isSaving)
        .accessibilityLabel(text(label))
        .accessibilityIdentifier("work.priority.\(id)")
    }

    private func tone(_ badge: MultiMacCopy.Key) -> MobileWorkPresentation.Tone {
        switch badge {
        case .priorityOnline: .success
        case .priorityAsleep, .priorityCompanyOnly: .attention
        default: .neutral
        }
    }

    private func text(_ key: MultiMacCopy.Key, rank: Int? = nil) -> String {
        MultiMacText.text(design, key, macName: name, rank: rank)
    }
}

/// The Mac priority page the Work tab and an assistant's model picker open.
struct WorkMacPriorityPage: View {
    let design: LiveDesign
    let store: WorkRelayPriorityStore
    /// The assistant whose exclusive Mac, if it has one, the page names.
    var agentPrincipal: NativeID?

    @Environment(\.colorScheme) private var scheme
    @State private var pin: WorkRelayPriorityStore.Pin?

    var body: some View {
        List { WorkMacPrioritySection(design: design, store: store, pin: pin) }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(design.kit.color(.ground, scheme: scheme).ignoresSafeArea())
            .phoneScreenName(MultiMacText.text(design, .prioritySectionTitle))
            .workMacPriority(store, design: design) {
                if let agentPrincipal { pin = await store.pin(agentPrincipal: agentPrincipal) }
            }
            .atumDesign(design)
            .accessibilityIdentifier("work.priority.page")
    }
}

/// An assistant's way to the priority list from its model picker.
struct OwnMacAccess {
    let store: WorkRelayPriorityStore
    let agentPrincipal: NativeID
}

/// The model picker's bar button for the owner's Mac priority.
struct OwnMacPriorityLink: View {
    let design: LiveDesign
    let access: OwnMacAccess

    var body: some View {
        NavigationLink {
            WorkMacPriorityPage(design: design, store: access.store, agentPrincipal: access.agentPrincipal)
        } label: {
            Image(design.symbol(AtumGlyph.laptop.rawValue))
        }
        .accessibilityLabel(MultiMacText.text(design, .prioritySectionTitle))
        .accessibilityIdentifier("assistant.models.mac-priority")
    }
}

extension View {
    /// Reads the priority while this list is on screen, again for another
    /// account, and speaks what came of a save. On the list, never on a
    /// section: a section hands its modifiers to each row. Nil does nothing.
    func workMacPriority(_ store: WorkRelayPriorityStore?, design: LiveDesign,
                         loaded: @escaping @MainActor () async -> Void = {}) -> some View {
        task(id: store?.generation) {
            guard let store else { return }
            await store.load()
            guard !Task.isCancelled else { return }
            await loaded()
        }
        .onChange(of: store?.notice) { _, notice in
            let key: MultiMacCopy.Key? = switch notice {
            case .savedPendingSync: .prioritySavedPendingSync
            case .conflict: .priorityConflict
            case .writeFailed: .priorityErrorWrite
            case nil: nil
            }
            if let key { AccessibilityNotification.Announcement(MultiMacText.text(design, key)).post() }
        }
    }
}
