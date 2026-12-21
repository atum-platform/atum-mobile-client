import AtumNativeAPI
import SwiftUI

// REQ-AGENT-CONTEXT-APPLE-GOOGLE-RELIABILITY-01 B-S2: the in-chat Gmail /
// Google Calendar write-proposal card. An assistant chat shows its room's
// first pending proposal above the composer, one at a time: what would be
// sent or saved (recipients, subject, body; event title, times, place; the
// mailbox change), with Approve and Decline. Only the exact snapshot shown is
// ever approved (`GoogleProposalsStore.approve(_:)` binds the digest). The
// list is read lazily: when the chat opens, when the app returns to it, and
// (debounced) when the assistant writes. `GoogleProposalPresentation`
// decides every state and string.

extension EnvironmentValues {
    /// The account's proposals store, installed by `AppRoot` for beta accounts only.
    @Entry var atumGoogleProposals: GoogleProposalsStore? = nil
}

/// The composer-stack slot: a calm settled line, then the room's pending card.
struct GoogleProposalCardSlot: View {
    let design: LiveDesign
    let proposals: GoogleProposalsStore
    let conversation: LiveConversationStore

    @Environment(\.scenePhase) private var scenePhase
    @State private var settled: Settled?
    @State private var failed: Set<String> = []
    @State private var lastRefresh: Date?
    @State private var refreshRequest = 0
    @State private var appearance: UUID?

    private struct Settled: Equatable {
        let proposalID: String
        let phase: GoogleProposalCardPhase
    }

    private var roomID: String { conversation.roomID }
    /// The newest row someone else wrote: a change may carry a new proposal.
    private var latestOtherRowID: String? { conversation.snapshot.rows.last { !$0.item.isOwn }?.id }

    var body: some View {
        VStack(spacing: 0) {
            if let settled, let message = settled.phase.message {
                GoogleProposalSettledLine(design: design, message: message)
                    .task(id: settled.proposalID) {
                        do { try await Task.sleep(for: GoogleProposalPresentation.settledVisibleFor) } catch { return }
                        if self.settled == settled { self.settled = nil }
                    }
            }
            if let proposal = GoogleProposalPresentation.visibleProposal(proposals.proposals, roomID: roomID) {
                let key = proposal.id + "\u{1F}" + proposal.digest
                GoogleProposalCardView(
                    design: design, proposal: proposal,
                    phase: GoogleProposalPresentation.phase(inFlight: proposals.inFlightDecisions[proposal.id],
                                                            resolution: nil,
                                                            failed: failed.contains(key)),
                    approve: { Task { await decide(proposal, key: key, approve: true) } },
                    decline: { Task { await decide(proposal, key: key, approve: false) } })
                    .id(key)
                    // Idempotent per (proposal, digest) in the store.
                    .task(id: key) {
                        guard !Task.isCancelled, !conversation.isClosed,
                              proposals.activeAccountID == conversation.ownUserID else { return }
                        await proposals.markDelivered(proposal)
                    }
            }
        }
        .onAppear { appearance = UUID() }
        .onDisappear { appearance = nil }
        .task(id: scenePhase) {
            if scenePhase == .active { await refresh(forced: true) }
        }
        .onChange(of: latestOtherRowID) { _, _ in refreshRequest &+= 1 }
        .task(id: refreshRequest) {
            // A burst of assistant rows asks for one read after the last.
            guard refreshRequest > 0 else { return }
            do { try await Task.sleep(for: GoogleProposalPresentation.refreshDebounce) } catch { return }
            // Keep the last change in a burst even if the chat just opened.
            let delay = GoogleProposalPresentation.remainingThrottle(now: Date(), lastRefresh: lastRefresh)
            if delay > 0 {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            }
            await refresh(forced: false)
        }
    }

    private func refresh(forced: Bool) async {
        guard !Task.isCancelled, proposals.activeAccountID == conversation.ownUserID else { return }
        let now = Date()
        guard GoogleProposalPresentation.shouldRefresh(now: now, lastRefresh: lastRefresh, forced: forced) else { return }
        lastRefresh = now
        await proposals.refresh()
    }

    private func decide(_ proposal: GoogleWriteProposal, key: String, approve: Bool) async {
        guard let appearance, proposal.room == roomID, !conversation.isClosed,
              proposals.activeAccountID == conversation.ownUserID else { return }
        failed.remove(key)
        let outcome = approve ? await proposals.approve(proposal) : await proposals.decline(proposal)
        guard self.appearance == appearance, !conversation.isClosed,
              proposals.activeAccountID == conversation.ownUserID,
              let phase = GoogleProposalPresentation.phase(outcome) else { return }
        if phase == .failed {
            failed.insert(key)
        } else if phase.isSettled {
            settled = Settled(proposalID: proposal.id, phase: phase)
            AccessibilityNotification.Announcement(words(phase.message)).post()
        }
    }

    private func words(_ phrase: GoogleCopy.Phrase?) -> String {
        phrase.map { AccountConnectionsWords.text($0, design: design) } ?? ""
    }
}

/// One proposal: the question, the structured preview and the two answers.
struct GoogleProposalCardView: View {
    let design: LiveDesign
    let proposal: GoogleWriteProposal
    let phase: GoogleProposalCardPhase
    let approve: @MainActor () -> Void
    let decline: @MainActor () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var expanded = false

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        let locale = Locale(identifier: design.locale)
        let card = GoogleProposalPresentation.card(proposal) {
            GoogleProposalPresentation.eventTime($0, locale: locale)
        }
        // The safe-area bar cannot scroll. Keep the complete draft and both
        // answers reachable with the keyboard up and at accessibility sizes.
        ViewThatFits(in: .vertical) {
            contents(card).fixedSize(horizontal: false, vertical: true)
            ScrollView { contents(card) }
                .scrollBounceBehavior(.basedOnSize)
        }
        .frame(maxHeight: 320)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(LiveGlass(design: design, radius: kit.phoneRadius(.lg)))
        .padding(.horizontal, kit.space(.s3))
        .padding(.vertical, kit.space(.s2))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.google-proposal")
    }

    private func contents(_ card: GoogleProposalCard) -> some View {
        VStack(alignment: .leading, spacing: kit.space(.s3)) {
            header(card)
            ForEach(Array(card.fields.enumerated()), id: \.offset) { _, field in
                fieldView(field)
            }
            if card.fields.contains(where: \.isLong) {
                Button(words(expanded ? GoogleCopy.showLess : GoogleCopy.showMore)) {
                    withMotion(.standard) { expanded.toggle() }
                }
                .buttonStyle(AtumQuietButtonStyle(atum: atum, scheme: scheme))
                .accessibilityIdentifier("chat.google-proposal.more")
            }
            ForEach(Array(card.notes.enumerated()), id: \.offset) { _, note in
                Text(words(note))
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let message = phase.message {
                Text(words(message))
                    .font(.footnote)
                    .foregroundStyle(atum.color(phase == .failed ? .danger : .soft, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("chat.google-proposal.status")
            }
            answers(card)
        }
        .padding(kit.space(.s4))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func header(_ card: GoogleProposalCard) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: kit.space(.s2)) {
            Image(atum.symbol(Self.glyph(card.kind)))
                .font(.body)
                .foregroundStyle(atum.color(.muted, scheme: scheme))
                .accessibilityHidden(true)
            Text(words(card.question ?? GoogleCopy.closed))
                .font(.headline)
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("chat.google-proposal.question")
        }
    }

    @ViewBuilder private func fieldView(_ field: GoogleProposalField) -> some View {
        let value: String = switch field.value {
        case let .verbatim(text): text
        case let .phrase(phrase): words(phrase)
        }
        let label = field.label.map(words)
        VStack(alignment: .leading, spacing: kit.space(.s1)) {
            if let label {
                Text(label)
                    .font(.caption)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
            }
            Text(verbatim: value)
                .font(field.isLong ? .callout : .body)
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .lineLimit(field.isLong && !expanded ? GoogleProposalPresentation.collapsedLineLimit : nil)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .ignore)
        // VoiceOver always reads the whole value, collapsed or not.
        .accessibilityLabel([label, value].compactMap { $0 }.joined(separator: ", "))
    }

    @ViewBuilder private func answers(_ card: GoogleProposalCard) -> some View {
        let busy = phase.isInFlight
        let approveButton = Button(action: approve) {
            Group {
                if phase == .approving {
                    AtomWait().frame(width: 20, height: 20)
                        .accessibilityLabel(words(GoogleCopy.approving))
                } else {
                    Text(words(GoogleCopy.approve))
                }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(AtumPrimaryButtonStyle(atum: atum, scheme: scheme))
        .disabled(busy)
        .accessibilityIdentifier("chat.google-proposal.approve")

        let declineButton = Button(action: decline) {
            Group {
                if phase == .declining {
                    AtomWait().frame(width: 20, height: 20)
                        .accessibilityLabel(words(GoogleCopy.declining))
                } else {
                    Text(words(GoogleCopy.decline))
                }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.atumSecondary)
        .disabled(busy)
        .accessibilityIdentifier("chat.google-proposal.decline")

        if !card.canApprove {
            declineButton
        } else if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: kit.space(.s2)) { approveButton; declineButton }
        } else {
            HStack(spacing: kit.space(.s2)) { declineButton; approveButton }
        }
    }

    private static func glyph(_ kind: GoogleProposalCard.Kind) -> AtumGlyph {
        switch kind {
        case .email: .mail
        case .calendar: .clock
        case .mailbox: .mailOpened
        case .label: .pin
        case .unknown: .info
        }
    }

    private func words(_ phrase: GoogleCopy.Phrase) -> String {
        AccountConnectionsWords.text(phrase, design: design)
    }
}

/// The answer, read once above the composer after the card leaves.
struct GoogleProposalSettledLine: View {
    let design: LiveDesign
    let message: GoogleCopy.Phrase

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        Text(AccountConnectionsWords.text(message, design: design))
            .font(.footnote)
            .multilineTextAlignment(.center)
            .foregroundStyle(atum.color(.soft, scheme: scheme))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, design.kit.space(.s4))
            .padding(.vertical, design.kit.space(.s1))
            .accessibilityIdentifier("chat.google-proposal.settled")
    }
}
