import AtumChat
import SwiftUI
import UIKit

// REQ-APPLE-INTEGRATIONS-01 Wave 3 (S4u): where an assistant chat shows the
// engine's prompts (`ApplePromptQueue.active`, one at a time). The consent
// card takes a place in the composer's stack, next to the other cards; the
// disclosure, the exact-preview confirm and the contact picker are sheets.
// Every answer goes through `ApplePromptPresenter.answer` with this chat's
// room: a prompt shows, and can be answered, only in the assistant chat whose
// request raised it (Sol R1 P1 #3).
//
// Nothing here exists unless `\.atumAppleSources` is set, which `AppRoot`
// does only while `AppleSourcesFeatureFlag` is on.

/// The in-chat slot: the calm notice line, then the consent card while a
/// consent prompt is active.
struct ApplePromptCardSlot: View {
    let design: LiveDesign
    let engine: AppleSourcesEngine
    let presenter: ApplePromptPresenter
    let roomID: String

    var body: some View {
        VStack(spacing: 0) {
            if let notice = presenter.visibleNotice(in: roomID, save: engine.lastCommittedSave) {
                AppleAddedBanner(design: design, notice: notice)
                    .task(id: notice) {
                        do { try await Task.sleep(for: AppleAddedBanner.visibleFor) } catch { return }
                        if presenter.notice == notice { presenter.clearNotice() }
                    }
            }
            if case let .consent(id, _, source, _)? = presenter.prompt(engine.prompts, room: roomID) {
                AppleContextCard(design: design, source: source,
                                 allow: { presenter.disclosurePromptID = id },
                                 notNow: { presenter.answer(engine.prompts, room: roomID, id: id, .notNow) })
                    .id(id)
            } else if let deniedSource = presenter.visibleDenial(in: roomID, denial: engine.lastDeniedPrompt),
                      engine.state.state(for: deniedSource) == .needsPermission {
                AppleDeniedCard(design: design, source: deniedSource,
                                openSettings: {
                                    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                                    UIApplication.shared.open(url)
                                },
                                dismiss: { presenter.clearDeniedSource() })
                    .id(deniedSource)
            }
        }
    }
}

/// The sheets for the active prompt and the presenter's bookkeeping.
struct ApplePromptSheets: ViewModifier {
    let design: LiveDesign
    let engine: AppleSourcesEngine?
    let presenter: ApplePromptPresenter
    let roomID: String

    func body(content: Content) -> some View {
        if let engine {
            content
                .atumSheet(item: Binding(
                    get: { ApplePromptSheetPolicy.sheet(for: presenter.prompt(engine.prompts, room: roomID),
                                                        disclosurePromptID: presenter.disclosurePromptID) },
                    set: { if $0 == nil { presenter.sheetDismissed(engine.prompts, room: roomID) } }
                )) { prompt in
                    sheet(prompt, engine: engine)
                        .onAppear { presenter.sheetPromptID = prompt.id }
                }
                .onDisappear { presenter.clearRoomState() }
                .onChange(of: roomID) { _, _ in
                    presenter.clearRoomState()
                    presenter.observe(engine.prompts, room: roomID)
                }
                .onChange(of: presenter.prompt(engine.prompts, room: roomID)?.id, initial: true) { _, _ in
                    presenter.observe(engine.prompts, room: roomID)
                }
                .onChange(of: engine.lastCommittedSave?.id) { _, _ in
                    presenter.observeCommittedSave(engine.lastCommittedSave, room: roomID)
                }
                .onChange(of: engine.lastDeniedPrompt?.id) { _, _ in
                    presenter.observeDeniedPrompt(engine.lastDeniedPrompt, room: roomID)
                }
                .onChange(of: engine.state.rows) { _, _ in
                    if let denied = presenter.deniedSource, engine.state.state(for: denied) != .needsPermission {
                        presenter.clearDeniedSource()
                    }
                }
        } else {
            content
        }
    }

    @ViewBuilder
    private func sheet(_ prompt: ApplePrompt, engine: AppleSourcesEngine) -> some View {
        let queue = engine.prompts
        let room = roomID
        switch prompt {
        case let .consent(id, _, source, _):
            AppleConsentSheet(design: design, source: source,
                              allow: { presenter.answer(queue, room: room, id: id, .allowed) },
                              notNow: { declinedAIConsent in
                                  // Declining the AI prerequisite is not a "Not
                                  // now" for this source: no 30-day quiet period.
                                  presenter.answer(queue, room: room, id: id,
                                                   declinedAIConsent ? .dismissed : .notNow)
                              })
        case let .confirm(id, _, preview):
            AppleConfirmSheet(design: design, preview: preview,
                              save: { presenter.answer(queue, room: room, id: id, .confirmed) },
                              cancel: { presenter.answer(queue, room: room, id: id, .dismissed) })
        case let .pickContact(id, _, query, candidates):
            let liveCandidates: [AppleContactCandidate] = if case let .pickContact(activeID, _, _, activeCandidates)? = queue.active,
                                                             activeID == id {
                activeCandidates
            } else {
                candidates
            }
            AppleContactPickSheet(design: design, query: query, candidates: liveCandidates,
                                  isLimited: engine.state.authorizations[.contacts] == .limited,
                                  pick: { contactID, valueID in
                                      presenter.answer(queue, room: room, id: id,
                                                       .picked(contactID: contactID, valueID: valueID))
                                  },
                                  noneOfThese: { presenter.answer(queue, room: room, id: id, .dismissed) },
                                  onApproveContacts: { ids in
                                      Task {
                                          await engine.refreshPickContactCandidates(promptID: id, roomID: room,
                                                                                    approvedIDs: ids)
                                      }
                                  })
        }
    }
}

/// Which active prompt is a sheet right now.
enum ApplePromptSheetPolicy {
    static func sheet(for active: ApplePrompt?, disclosurePromptID: UUID?) -> ApplePrompt? {
        switch active {
        case .confirm?, .pickContact?: active
        case let .consent(id, _, _, _)?: id == disclosurePromptID ? active : nil
        case nil: nil
        }
    }

    /// Whether the chat is covered (B13: nothing is marked read meanwhile).
    static func covers(_ active: ApplePrompt?, disclosurePromptID: UUID?) -> Bool {
        sheet(for: active, disclosurePromptID: disclosurePromptID) != nil
    }
}
