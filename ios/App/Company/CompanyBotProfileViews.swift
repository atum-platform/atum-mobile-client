import AtumChat
import AtumDesign
import AtumNativeAPI
import SwiftUI
import UIKit

// REQ-TEAMSPACE-SLACK-UX-NAMED-BOT-01 Wave M2b: the company bot in Team Space
// settings › AI. Members and admins see a read-only identity card; only the
// current workspace owner (`CompanyBotProfileStore.canEdit`) gets the editor for
// the name, `@*_bot` handle, portrait and instructions. A disabled (`404`) or
// forbidden (`403`) profile draws the legacy Chief of Staff card unchanged.
// Every string is the locked M2a copy (`CompanyBotProfilePendingCopy`) or an
// existing `AtumCopy` export key.

/// The root's bot profile hooks for the company overview.
struct CompanyBotProfileActions {
    let store: CompanyBotProfileStore
    /// Binds the store to the account, the open company and the domain client
    /// (`LiveAppModel.syncCompanyBotProfile`).
    let sync: @MainActor () -> Void
    /// Uploads a preset portrait's PNG to Matrix media; only an `mxc://` answer comes back.
    let uploadPortrait: @MainActor (Data) async -> String?

    /// An owner can be demoted without a change to the profile revision.
    @MainActor
    func refresh(companyID: String) async {
        sync()
        guard store.companyID?.rawValue == companyID else { return }
        await store.refresh()
    }
}

/// Locked M2a copy with the pinned export winning, plus the existing export keys
/// the editor reuses.
@MainActor
struct CompanyBotCopy {
    let design: LiveDesign

    func text(_ key: CompanyBotProfilePendingCopy.Key,
              _ arguments: [CompanyBotProfilePendingCopy.Argument] = []) -> String {
        CompanyBotProfilePendingCopy.text(key, locale: design.locale, arguments: arguments,
                                          exported: { exportKey, values in exported(exportKey, values) })
    }

    private func exported(_ exportKey: String, _ values: [CompanyBotProfilePendingCopy.Argument]) -> String? {
        guard design.copy.contains(exportKey) else { return nil }
        return design.text(exportKey, arguments: values.map { value -> AtumCopy.Argument in
            switch value {
            case let .text(text): return .text(text)
            case let .number(number): return .number(number)
            }
        })
    }

    /// `C-14d`: "You can change {bot}'s handle again in N days."
    func cooldown(botName: String, retryAfterSeconds: Int) -> String {
        CompanyBotProfilePresentation.formatRenameCooldown(
            botName: botName, retryAfterSeconds: retryAfterSeconds, locale: design.locale,
            exported: { exportKey, values in exported(exportKey, values) })
    }

    /// The bot's state line, nil while ready.
    func stateLine(_ identity: CompanyBotIdentity, botName: String) -> String? {
        identity.stateKey.map { text($0, [.text(botName)]) }
    }

    func nameProblem(_ problem: CompanyBotProfilePresentation.DisplayNameProblem) -> String {
        let base = "src.matrix.assistant-card.copy.assistantCardCopies.problems."
        switch problem {
        case .empty: return design.text(base + "empty")
        case .tooLong: return design.text(base + "tooLong")
        case .reserved: return design.text(base + "reserved")
        case .checkMark: return design.text(base + "checkMark")
        case .controlCharacters: return design.text(base + "noLetters")
        }
    }

    func handleNote(_ note: CompanyBotHandleNote, botName: String) -> String? {
        switch note {
        case .none: return nil
        case .checking: return design.text("shared.matrix-alias-copy.copy.checking")
        case let .available(handle): return text(.handleAvailable, [.text(handle)])
        case let .unavailable(handle): return text(.handleUnavailable, [.text(handle)])
        case let .reserved(handle): return text(.handleReserved, [.text(handle)])
        case .suffixRequired: return text(.handleSuffixRequired)
        case .invalid: return text(.handleInvalid)
        case .checkFailed: return design.text("desktop.atum.account.handleFailed")
        case let .cooldown(seconds): return cooldown(botName: botName, retryAfterSeconds: seconds)
        case .pending: return text(.handlePendingNote, [.text(botName)])
        }
    }

    var nameField: String { design.text("src.matrix.assistant-card.copy.assistantCardCopies.nameField") }
    var nameHelper: String { design.text("src.matrix.assistant-card.copy.assistantCardCopies.nameHelper") }
    var handleField: String { design.text("shared.matrix-alias-copy.copy.handle") }
    var handlePlaceholder: String { design.text("src.matrix.roster-create-copy.copies.handlePlaceholder") }
    var instructions: String { design.text("src.matrix.assistant-card.copy.assistantCardCopies.instructions") }
    var instructionsFootnote: String { design.text("src.matrix.assistant-card.copy.assistantCardCopies.footnote") }
    var save: String { design.text("shared.matrix-alias-copy.copy.save") }
    var saving: String { design.text("src.matrix.assistant-card.copy.assistantCardCopies.saving") }
    var saved: String { design.text("src.matrix.assistant-card.copy.assistantCardCopies.saved") }
    var saveFailed: String { design.text("src.matrix.assistant-card.copy.assistantCardCopies.saveFailed") }
    var retry: String { design.text("src.matrix.assistant-card.copy.assistantCardCopies.retry") }
    func loadFailed(_ botName: String) -> String {
        design.text("src.matrix.assistant-card.copy.assistantCardCopies.loadFailed", arguments: [.text(botName)])
    }
}

/// The bundled illustrated portraits (`pack: 1`). A preset whose PNG is not in the
/// app bundle is not offered, so a choice can always be uploaded.
enum CompanyBotPortraitArt {
    static func image(_ preset: CompanyBotProfilePresentation.PresetPortrait) -> UIImage? {
        UIImage(named: preset.assetName)
    }

    static var available: [CompanyBotProfilePresentation.PresetPortrait] {
        CompanyBotProfilePresentation.presetPortraits.filter { image($0) != nil }
    }

    /// Plan §3.5: a company with no bot photo draws its deterministic preset locally.
    static func defaultImage(companyID: String?) -> UIImage? {
        companyID.flatMap { image(CompanyBotProfilePresentation.defaultPreset(forCompanyID: $0)) }
    }
}

/// The company bot's face: its `mxc://` portrait, else the company's default
/// preset when bundled, else the generic assistant mark.
struct CompanyBotFace: View {
    let identity: CompanyBotIdentity
    let name: String
    let size: CGFloat
    var companyID: String?
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?

    var body: some View {
        if identity.avatarMxc == nil, identity.source == .profile,
           let preset = CompanyBotPortraitArt.defaultImage(companyID: companyID) {
            Image(uiImage: preset)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(Circle())
                .accessibilityHidden(true)
        } else {
            MatrixFace(kind: .assistant, name: name, matrixURI: identity.avatarMxc, size: size,
                       loadMatrixThumbnail: loadMatrixThumbnail)
        }
    }
}

// MARK: Settings › AI

/// The AI section's bot row. With no profile (off, denied, unread) it is the
/// legacy Chief of Staff card exactly as before; with one it is the named
/// identity card, and for the owner a way into the editor.
struct CompanyBotProfileSection: View {
    let design: LiveDesign
    let companyID: String
    let chief: ChiefOfStaffRowPresentation?
    let actions: CompanyBotProfileActions?
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?

    var body: some View {
        if let actions {
            CompanyBotProfileCard(design: design, companyID: companyID, chief: chief, actions: actions,
                                  store: actions.store, loadMatrixThumbnail: loadMatrixThumbnail)
        } else if let chief {
            CompanyBotLegacyCard(design: design, chief: chief)
        }
    }
}

/// The pre-M2b card: the legacy label and the generic assistant mark.
private struct CompanyBotLegacyCard: View {
    let design: LiveDesign
    let chief: ChiefOfStaffRowPresentation
    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var team: TeamSpaceCopy { TeamSpaceCopy(design: design) }

    var body: some View {
        Section {
            HStack(spacing: atum.kit.space(.s3)) {
                MatrixFace(kind: .assistant, name: team.chiefOfStaff, matrixURI: nil, size: 28,
                           loadMatrixThumbnail: nil)
                Text(verbatim: DirectMessagesCopy(design: design).companyBotName(
                    bot: chief.bot, platformName: chief.platformName,
                    onboardingDisplayName: chief.onboardingDisplayName))
                Spacer()
                Text(verbatim: DirectMessagesCopy(design: design).line(chief.status)
                     ?? design.text("shared.matrix-company-private-cos-copy.matrixCompanyPrivateCosCopy.ready"))
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
            }
            .frame(minHeight: 44)
            .listRowBackground(atum.color(.cell, scheme: scheme))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("company.overview.chief")
        }
    }
}

private struct CompanyBotProfileCard: View {
    let design: LiveDesign
    let companyID: String
    let chief: ChiefOfStaffRowPresentation?
    let actions: CompanyBotProfileActions
    @ObservedObject var store: CompanyBotProfileStore
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var copy: CompanyBotCopy { CompanyBotCopy(design: design) }

    private var access: CompanyBotEditorAccess { CompanyBotEditorAccess.resolve(store, companyID: companyID) }
    private var identity: CompanyBotIdentity { CompanyBotIdentity.resolve(store.profile, companyID: companyID) }
    private var fallbackName: String {
        DirectMessagesCopy(design: design).chiefOfStaff(platformName: chief?.platformName)
    }

    var body: some View {
        Group {
            switch access {
            case .hidden:
                if let chief {
                    CompanyBotLegacyCard(design: design, chief: chief)
                }
            case .readOnly, .owner:
                Section {
                    identityRow
                    if access == .owner {
                        NavigationLink {
                            CompanyBotProfileEditor(design: design, companyID: companyID, actions: actions,
                                                    store: store, loadMatrixThumbnail: loadMatrixThumbnail)
                        } label: {
                            Label { Text(verbatim: copy.text(.namingNudgeAction)) } icon: {
                                Image(atum.symbol(.pencil))
                            }
                            .frame(minHeight: 44)
                        }
                        .listRowBackground(atum.color(.cell, scheme: scheme))
                        .accessibilityIdentifier("company.overview.bot.edit")
                    }
                } footer: {
                    if access == .owner, !identity.isNamed {
                        Text(verbatim: copy.text(.namingNudgeBody))
                            .accessibilityIdentifier("company.overview.bot.nudge")
                    }
                }
            }
        }
    }

    private var identityRow: some View {
        let name = identity.name(fallback: fallbackName)
        let line = copy.stateLine(identity, botName: name)
            ?? chief.flatMap { DirectMessagesCopy(design: design).line($0.status) }
        return HStack(spacing: atum.kit.space(.s3)) {
            CompanyBotFace(identity: identity, name: name, size: 40, companyID: companyID,
                           loadMatrixThumbnail: loadMatrixThumbnail)
            VStack(alignment: .leading, spacing: atum.kit.space(.s1)) {
                Text(verbatim: name)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .lineLimit(1)
                if let handle = identity.displayHandle {
                    Text(verbatim: handle)
                        .font(.footnote)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .lineLimit(1)
                        .accessibilityIdentifier("company.overview.bot.handle")
                }
            }
            Spacer(minLength: atum.kit.space(.s2))
            if let line {
                Text(verbatim: line)
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .multilineTextAlignment(.trailing)
            }
        }
        .frame(minHeight: 44)
        .listRowBackground(atum.color(.cell, scheme: scheme))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("company.overview.bot")
    }
}

// MARK: Owner editor

/// The owner's editor: name, `@*_bot` handle, portrait and instructions, saved
/// with CAS on `profileRevision`. A concurrent save keeps the owner's draft and
/// shows the latest profile beneath it. Anyone else never reaches it; losing
/// owner access while it is open closes it.
struct CompanyBotProfileEditor: View {
    let design: LiveDesign
    let companyID: String
    let actions: CompanyBotProfileActions
    @ObservedObject var store: CompanyBotProfileStore
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?

    @State private var draft: CompanyBotProfileEditorDraft?
    @State private var openedGeneration: UInt64?
    @State private var saving = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var failure: CompanyBotProfileFailure?
    @State private var savedTick = 0
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var copy: CompanyBotCopy { CompanyBotCopy(design: design) }

    private var access: CompanyBotEditorAccess { CompanyBotEditorAccess.resolve(store, companyID: companyID) }
    private var identity: CompanyBotIdentity { CompanyBotIdentity.resolve(store.profile, companyID: companyID) }
    /// The bot's effective name for copy arguments (the server's computed default while unnamed).
    private var botName: String {
        store.profile?.displayName ?? CompanyBotProfilePresentation.computedDefaultName(companyName: nil,
                                                                                        locale: design.locale)
    }

    var body: some View {
        List {
            if isCurrentEditor, let binding = draftBinding {
                if store.hasConflictNeedingReview {
                    conflictBanner
                }
                previewSection(binding.wrappedValue)
                portraitSection(binding)
                nameSection(binding)
                handleSection(binding)
                instructionsSection(binding)
                if let failure, failure != .revisionConflict, let text = failureText(failure) {
                    Section {
                        Text(verbatim: text)
                            .font(.footnote)
                            .foregroundStyle(atum.color(.danger, scheme: scheme))
                            .listRowBackground(Color.clear)
                            .accessibilityIdentifier("company.bot.editor.error")
                    }
                }
            }
        }
        .disabled(saving || store.isSaving)
        .interactiveDismissDisabled(saving)
        .navigationBarBackButtonHidden(saving)
        .phoneScreenName(copy.text(.namingNudgeAction))
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    Task { await save() }
                } label: {
                    if saving {
                        Text(verbatim: copy.saving)
                    } else {
                        Text(verbatim: copy.save)
                    }
                }
                .disabled(!canSave)
                .accessibilityIdentifier("company.bot.editor.save")
            }
        }
        .sensoryFeedback(.success, trigger: savedTick)
        .onAppear(perform: openDraft)
        .task(id: scenePhase) {
            guard scenePhase == .active, isCurrentEditor else { return }
            await store.refresh()
        }
        .onChange(of: store.profile) { _, profile in
            guard isCurrentEditor, let profile, !saving else { return }
            draft?.rebase(onto: profile)
        }
        .onChange(of: isCurrentEditor) { _, current in
            if !current { dismiss() }
        }
        .onDisappear {
            if isCurrentEditor { store.clearHandleCheck() }
            openedGeneration = nil
        }
        .accessibilityIdentifier("company.bot.editor")
    }

    private var isCurrentEditor: Bool {
        openedGeneration == store.currentGeneration && access == .owner
            && draft?.baseline.companyID == companyID
    }

    private var draftBinding: Binding<CompanyBotProfileEditorDraft>? {
        guard let previous = draft else { return nil }
        return Binding(get: { draft ?? previous }, set: { next in
            guard isCurrentEditor, !saving, !store.isSaving else { return }
            let handleMoved = next.handle != draft?.handle
            draft = next
            store.setUnsavedDraft(next.storeDraft)
            if handleMoved { checkHandle(next) }
        })
    }

    private var canSave: Bool {
        guard isCurrentEditor, let draft else { return false }
        return draft.canSave(check: store.handleCheckState, cooldownUntil: store.renameCooldownUntil,
                             now: Date(), isSaving: saving || store.isSaving)
    }

    private func openDraft() {
        guard access == .owner, let profile = store.profile else { dismiss(); return }
        openedGeneration = store.currentGeneration
        var opened = CompanyBotProfileEditorDraft(profile: profile)
        opened.apply(store.unsavedDraft)
        draft = opened
        checkHandle(opened)
    }

    private func checkHandle(_ next: CompanyBotProfileEditorDraft) {
        failure = nil
        guard next.handleChanged, case let .valid(normalized, _) = next.handleValidation else {
            store.clearHandleCheck()
            return
        }
        store.scheduleHandleCheck(normalized)
    }

    // MARK: Sections

    private var conflictBanner: some View {
        Section {
            Label {
                Text(verbatim: copy.text(.conflictRevisionReloaded))
                    .font(.subheadline)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
            } icon: {
                Image(atum.symbol(.info))
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
            }
            .padding(atum.kit.space(.s3))
            .modifier(LiveGlass(design: design, radius: Double(atum.kit.phoneRadius(.lg))))
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            .accessibilityIdentifier("company.bot.editor.conflict")
        }
    }

    private func previewSection(_ draft: CompanyBotProfileEditorDraft) -> some View {
        let name = draft.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? botName : draft.displayName
        return Section {
            HStack(spacing: atum.kit.space(.s3)) {
                previewFace(draft, name: name)
                VStack(alignment: .leading, spacing: atum.kit.space(.s1)) {
                    Text(verbatim: name)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .lineLimit(2)
                    if let handle = CompanyBotProfilePresentation.effectiveHandle(draft.handle) {
                        Text(verbatim: handle)
                            .font(.subheadline)
                            .foregroundStyle(atum.color(.soft, scheme: scheme))
                    }
                }
            }
            .listRowBackground(Color.clear)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("company.bot.editor.preview")
        }
    }

    @ViewBuilder
    private func previewFace(_ draft: CompanyBotProfileEditorDraft, name: String) -> some View {
        switch draft.portrait {
        case let .preset(preset):
            if let image = CompanyBotPortraitArt.image(preset) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 56, height: 56)
                    .clipShape(Circle())
                    .accessibilityHidden(true)
            }
        case .clear:
            CompanyBotFace(identity: .legacyFallback, name: name, size: 56, loadMatrixThumbnail: nil)
        case .unchanged:
            CompanyBotFace(identity: identity, name: name, size: 56, companyID: companyID,
                           loadMatrixThumbnail: loadMatrixThumbnail)
        }
    }

    private func portraitSection(_ draft: Binding<CompanyBotProfileEditorDraft>) -> some View {
        let presets = CompanyBotPortraitArt.available
        let hasPhoto = draft.wrappedValue.baseline.avatarMxc != nil
        return Section {
            if !presets.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: atum.kit.space(.s3)) {
                        ForEach(presets) { preset in
                            presetTile(preset, draft: draft)
                        }
                    }
                    .padding(.vertical, atum.kit.space(.s1))
                }
                .listRowBackground(atum.color(.cell, scheme: scheme))
                .accessibilityIdentifier("company.bot.editor.presets")
            }
            if hasPhoto || draft.wrappedValue.portrait != .unchanged {
                Button(role: .destructive) {
                    draft.wrappedValue.portrait = hasPhoto ? .clear : .unchanged
                } label: {
                    Label { Text(verbatim: copy.text(.portraitRemoveAction)) } icon: {
                        Image(atum.symbol(.trash))
                    }
                    .frame(minHeight: 44)
                }
                .disabled(draft.wrappedValue.portrait == .clear)
                .listRowBackground(atum.color(.cell, scheme: scheme))
                .accessibilityIdentifier("company.bot.editor.portrait.remove")
            }
        } header: {
            Text(verbatim: copy.text(.portraitPickerLabel))
        }
    }

    private func presetTile(_ preset: CompanyBotProfilePresentation.PresetPortrait,
                            draft: Binding<CompanyBotProfileEditorDraft>) -> some View {
        let selected = draft.wrappedValue.portrait == .preset(preset)
        return Button {
            draft.wrappedValue.portrait = selected ? .unchanged : .preset(preset)
        } label: {
            if let image = CompanyBotPortraitArt.image(preset) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 52, height: 52)
                    .clipShape(Circle())
                    .padding(atum.kit.space(.s1))
                    .overlay(Circle().strokeBorder(atum.color(selected ? .ink : .frame, scheme: scheme),
                                                   lineWidth: selected ? 2 : 0.5))
                    .frame(minWidth: 44, minHeight: 44)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: copy.text(.portraitPickerLabel)))
        .accessibilityValue(Text(verbatim: String(preset.index + 1)))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("company.bot.editor.preset." + preset.id)
    }

    private func nameSection(_ draft: Binding<CompanyBotProfileEditorDraft>) -> some View {
        let problem: String? = {
            if case let .invalid(problem)? = draft.wrappedValue.nameValidation { return copy.nameProblem(problem) }
            return nil
        }()
        return Section {
            TextField(text: draft.displayName, prompt: Text(verbatim: botName)) {
                Text(verbatim: copy.nameField)
            }
            .textInputAutocapitalization(.words)
            .autocorrectionDisabled()
            .frame(minHeight: 44)
            .listRowBackground(atum.color(.cell, scheme: scheme))
            .accessibilityIdentifier("company.bot.editor.name")
        } header: {
            Text(verbatim: copy.nameField)
        } footer: {
            Text(verbatim: problem ?? copy.nameHelper)
                .foregroundStyle(atum.color(problem == nil ? .soft : .danger, scheme: scheme))
                .accessibilityIdentifier("company.bot.editor.name.note")
        }
    }

    private func handleSection(_ draft: Binding<CompanyBotProfileEditorDraft>) -> some View {
        let note = draft.wrappedValue.handleNote(check: store.handleCheckState,
                                                 cooldownSeconds: store.renameCooldownSeconds,
                                                 cooldownUntil: store.renameCooldownUntil,
                                                 pendingHandle: identity.pendingHandle,
                                                 now: Date())
        // A pending hold has its own row; the footer carries every other note.
        let text: String? = {
            if case .pending = note { return nil }
            return copy.handleNote(note, botName: botName)
        }()
        let tone: AtumColorRole = {
            switch note {
            case .available, .checking, .pending, .none: return .soft
            case .unavailable, .reserved, .suffixRequired, .invalid, .checkFailed, .cooldown: return .danger
            }
        }()
        return Section {
            TextField(text: draft.handle, prompt: Text(verbatim: copy.handlePlaceholder)) {
                Text(verbatim: copy.handleField)
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.asciiCapable)
            .frame(minHeight: 44)
            .listRowBackground(atum.color(.cell, scheme: scheme))
            .accessibilityIdentifier("company.bot.editor.handle")
            if identity.pendingHandle != nil {
                Label { Text(verbatim: copy.text(.handlePendingNote, [.text(botName)])) } icon: {
                    Image(atum.symbol(.clock))
                }
                .font(.footnote)
                .foregroundStyle(atum.color(.soft, scheme: scheme))
                .listRowBackground(atum.color(.cell, scheme: scheme))
                .accessibilityIdentifier("company.bot.editor.handle.pending")
            }
        } header: {
            Text(verbatim: copy.handleField)
        } footer: {
            // Explicit `_bot` guidance, then the live availability or cooldown line.
            VStack(alignment: .leading, spacing: atum.kit.space(.s1)) {
                if let text {
                    Text(verbatim: text)
                        .foregroundStyle(atum.color(tone, scheme: scheme))
                        .accessibilityIdentifier("company.bot.editor.handle.note")
                }
                Text(verbatim: copy.text(.handleInvalid))
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
            }
        }
    }

    private func instructionsSection(_ draft: Binding<CompanyBotProfileEditorDraft>) -> some View {
        Section {
            TextEditor(text: draft.soul)
                .frame(minHeight: 140)
                .listRowBackground(atum.color(.cell, scheme: scheme))
                .accessibilityLabel(Text(verbatim: copy.instructions))
                .accessibilityIdentifier("company.bot.editor.instructions")
            // Model: a read-only line (Plan §3.4); reasoning and skills are kept as they are, not drawn.
            HStack {
                Text(verbatim: copy.text(.editorModelLabel))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                Spacer()
                Text(verbatim: copy.text(.editorModelManagedByAtum))
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
            }
            .frame(minHeight: 44)
            .listRowBackground(atum.color(.cell, scheme: scheme))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("company.bot.editor.model")
        } header: {
            Text(verbatim: copy.instructions)
        } footer: {
            Text(verbatim: copy.instructionsFootnote)
        }
    }

    private func failureText(_ failure: CompanyBotProfileFailure) -> String? {
        switch failure {
        case .revisionConflict, .cancelled, .forbidden, .disabled: return nil
        case let .renameTooSoon(seconds, _): return copy.cooldown(botName: botName, retryAfterSeconds: seconds)
        case .handleUnavailable:
            return draft.flatMap { CompanyBotProfilePresentation.effectiveHandle($0.handle) }
                .map { copy.text(.handleUnavailable, [.text(String($0.dropFirst()))]) } ?? copy.saveFailed
        case .handleReserved:
            return draft.flatMap { CompanyBotProfilePresentation.effectiveHandle($0.handle) }
                .map { copy.text(.handleReserved, [.text(String($0.dropFirst()))]) } ?? copy.saveFailed
        case .nameReserved: return copy.nameProblem(.reserved)
        default: return copy.saveFailed
        }
    }

    // MARK: Save

    /// Portrait upload first (presets end as `mxc://` like a custom photo), then
    /// the profile write with CAS, then the handle. The draft survives any failure.
    private func save() async {
        guard canSave, let current = draft else { return }
        saving = true
        failure = nil
        defer { saving = false }

        var avatarPatch: CompanyBotAvatarPatch = .unchanged
        if case let .preset(preset) = current.portrait {
            guard let png = CompanyBotPortraitArt.image(preset)?.pngData(),
                  let patch = current.portrait.patch(uploadedMxc: await actions.uploadPortrait(png)) else {
                failure = .unavailable
                return
            }
            avatarPatch = patch
        } else if let patch = current.portrait.patch(uploadedMxc: nil) {
            avatarPatch = patch
        }
        // The upload awaited: still the owner of the same company?
        guard isCurrentEditor, !Task.isCancelled else { return }

        store.setUnsavedDraft(current.storeDraft)
        do {
            if current.profileChanged {
                guard let write = current.profileWrite(avatarPatch: avatarPatch) else {
                    failure = .invalid
                    return
                }
                _ = try await store.saveProfile(expectedProfileRevision: write.expectedProfileRevision,
                                                expectedDefinitionRevision: write.expectedDefinitionRevision,
                                                displayName: write.displayName,
                                                avatarMxc: write.avatarMxc,
                                                definition: write.definition)
                // The profile part is saved: the draft keeps only the handle edit.
                guard isCurrentEditor, let profile = store.profile else { return }
                var next = CompanyBotProfileEditorDraft(profile: profile)
                if current.handleChanged { next.handle = current.handle }
                draft = next
                store.setUnsavedDraft(next.storeDraft)
            }
            if let pending = draft, pending.handleChanged {
                guard pending.handleSubmittable(check: store.handleCheckState,
                                                cooldownUntil: store.renameCooldownUntil, now: Date()),
                      case let .valid(normalized, _) = pending.handleValidation else { return }
                _ = try await store.updateHandle(normalized)
                guard isCurrentEditor else { return }
            }
            store.setUnsavedDraft(nil)
            store.clearHandleCheck()
            if let profile = store.profile { draft = CompanyBotProfileEditorDraft(profile: profile) }
            savedTick &+= 1
        } catch let error as CompanyBotProfileFailure {
            guard isCurrentEditor else { return }
            if let profile = store.profile { draft?.rebase(onto: profile) }
            failure = error
        } catch {
            failure = .transportUnavailable
        }
    }
}

// MARK: Team Space chats (REQ-TEAMSPACE-BOT-PROFILE-HEADER-CLICK-01)

/// The open company's bot inside one verified Team Space chat: a channel, its
/// threads, or the bot's own private DM. Built by the chat host only when
/// `CompanyBotChatPolicy.admits` (never for an unverified bot-DM claim, a
/// Personal chat or another company's room). The views below read the store
/// live, so a rename made on the server lands in place.
struct CompanyBotChatContext {
    let scope: CompanyBotChatPolicy.Scope
    var companyID: String { scope.companyID }
    let companyName: String?
    /// The identity the chat was drawn with (`CompanyWorkspaceModel.botIdentity(roomID:)`).
    let identity: CompanyBotIdentity
    /// The legacy label while the profile is off, denied or not read yet.
    let fallbackName: String
    let actions: CompanyBotProfileActions
    /// The chat is the bot's private DM (`privateCos`).
    let isPrivateBotDM: Bool
    /// Opens the bot's private DM from a channel or thread; nil inside the DM.
    var openDirectMessage: (@MainActor () async -> Bool)?

    var store: CompanyBotProfileStore { actions.store }

    /// A cleared store must retire the sheet's previous identity too.
    @MainActor func resolvedIdentity(_ store: CompanyBotProfileStore) -> CompanyBotIdentity {
        CompanyBotIdentity.resolve(store.profile, companyID: companyID)
    }
}

/// Reference-stable box for opening the company bot's profile so
/// `CompanyBotChatRows` compares by value + action identity and unrelated
/// parent re-renders never defeat `ChatRowView.equatable()`.
@MainActor
final class CompanyBotOpenAction: Equatable {
    var handler: @MainActor () -> Void

    init(_ handler: @escaping @MainActor () -> Void = {}) {
        self.handler = handler
    }

    func callAsFunction() { handler() }

    nonisolated static func == (lhs: CompanyBotOpenAction, rhs: CompanyBotOpenAction) -> Bool {
        lhs === rhs
    }
}

/// The transcript's hook: which flat-run rows are the bot's, and what a tap on
/// its face or name opens (its DM's panel, or the profile sheet elsewhere).
struct CompanyBotChatRows: Equatable {
    let companyID: String
    let identity: CompanyBotIdentity
    let isPrivateBotDM: Bool
    let openAction: CompanyBotOpenAction

    init(companyID: String, identity: CompanyBotIdentity, isPrivateBotDM: Bool,
         openAction: CompanyBotOpenAction) {
        self.companyID = companyID
        self.identity = identity
        self.isPrivateBotDM = isPrivateBotDM
        self.openAction = openAction
    }

    init(context: CompanyBotChatContext, openAction: CompanyBotOpenAction) {
        self.init(companyID: context.companyID, identity: context.identity,
                  isPrivateBotDM: context.isPrivateBotDM, openAction: openAction)
    }

    @MainActor init(context: CompanyBotChatContext, open: @escaping @MainActor () -> Void) {
        self.init(context: context, openAction: CompanyBotOpenAction(open))
    }

    @MainActor func open() { openAction() }

    func isBot(_ item: ChatItem, neutralRoomFace: Bool) -> Bool {
        CompanyBotChatPolicy.isBotSender(senderID: item.sender, isOwn: item.isOwn, identity: identity,
                                         isPrivateBotDM: isPrivateBotDM, neutralRoomFace: neutralRoomFace)
    }

    func name(matrixName: String?, fallback: String) -> String {
        CompanyBotChatPolicy.senderName(identity: identity, matrixName: matrixName, fallback: fallback)
    }
}

/// The bot's face from the store, live: its photo, else the company's preset.
struct CompanyBotLiveFace: View {
    let context: CompanyBotChatContext
    @ObservedObject var store: CompanyBotProfileStore
    let size: CGFloat
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?

    var body: some View {
        let identity = context.resolvedIdentity(store)
        CompanyBotFace(identity: identity, name: identity.name(fallback: context.fallbackName), size: size,
                       companyID: context.companyID, loadMatrixThumbnail: loadMatrixThumbnail)
    }
}

/// Who the bot is, centred: its 72 pt face, canonical name, `@handle`, the
/// company and, while not ready, its state line.
struct CompanyBotIdentityHeader: View {
    let design: LiveDesign
    let context: CompanyBotChatContext
    @ObservedObject var store: CompanyBotProfileStore
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        let identity = context.resolvedIdentity(store)
        let name = identity.name(fallback: context.fallbackName)
        VStack(spacing: atum.kit.space(.s2)) {
            CompanyBotFace(identity: identity, name: name, size: 72, companyID: context.companyID,
                           loadMatrixThumbnail: loadMatrixThumbnail)
            Text(verbatim: name)
                .font(.title2.weight(.semibold))
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("company.bot.profile.name")
            if let handle = identity.displayHandle {
                Text(verbatim: handle)
                    .font(.subheadline)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .accessibilityIdentifier("company.bot.profile.handle")
            }
            if let companyName = context.companyName, !companyName.isEmpty {
                Text(verbatim: companyName)
                    .font(.footnote)
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .accessibilityIdentifier("company.bot.profile.company")
            }
            if let line = CompanyBotCopy(design: design).stateLine(identity, botName: name) {
                Text(verbatim: line)
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("company.bot.profile.state")
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("company.bot.profile.header")
    }
}

/// The profile rows under the header, in the DM's panel and the profile sheet:
/// a read-only `@handle` line for everyone the profile answers, and for the
/// current owner only a way into `CompanyBotProfileEditor` (pushed as
/// `ChatPanelPolicy.Page.companyBot`) with the naming nudge. A disabled (`404`)
/// or forbidden (`403`) profile draws nothing: the legacy panel stays as it was.
/// Members and admins never see an edit control or the definition.
struct CompanyBotChatProfileSection: View {
    let design: LiveDesign
    let context: CompanyBotChatContext
    @ObservedObject var store: CompanyBotProfileStore

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var copy: CompanyBotCopy { CompanyBotCopy(design: design) }

    var body: some View {
        let access = CompanyBotEditorAccess.resolve(store, companyID: context.companyID)
        let identity = context.resolvedIdentity(store)
        if access != .hidden, identity.displayHandle != nil || access == .owner {
            Section {
                if let handle = identity.displayHandle {
                    HStack(spacing: atum.kit.space(.s3)) {
                        Text(verbatim: copy.handleField)
                            .foregroundStyle(atum.color(.ink, scheme: scheme))
                        Spacer(minLength: atum.kit.space(.s2))
                        Text(verbatim: handle)
                            .foregroundStyle(atum.color(.soft, scheme: scheme))
                            .lineLimit(1)
                    }
                    .frame(minHeight: 44)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("company.bot.profile.handle.row")
                }
                if access == .owner {
                    NavigationLink(value: ChatPanelPolicy.Page.companyBot) {
                        Label { Text(verbatim: copy.text(.namingNudgeAction)) } icon: {
                            Image(atum.symbol(.pencil))
                        }
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("company.bot.profile.edit")
                }
            } footer: {
                if access == .owner, !identity.isNamed {
                    Text(verbatim: copy.text(.namingNudgeBody))
                        .accessibilityIdentifier("company.bot.profile.nudge")
                }
            }
            .listRowBackground(atum.color(.cell, scheme: scheme))
        }
    }
}

/// Slack's profile card for the bot, opened from its face or name in a Team
/// Space channel or thread: who it is, Message (its private DM), and for the
/// owner the editor. Refreshes the profile when it opens; the chat closes it on
/// a room, account or company change.
struct CompanyBotProfileSheet: View {
    let design: LiveDesign
    let context: CompanyBotChatContext
    @ObservedObject var store: CompanyBotProfileStore
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?
    let message: () -> Void
    let close: () -> Void

    @State private var path: [ChatPanelPolicy.Page] = []
    @State private var height: PresentationDetent = .medium
    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    CompanyBotIdentityHeader(design: design, context: context, store: store,
                                             loadMatrixThumbnail: loadMatrixThumbnail)
                        .listRowBackground(Color.clear)
                }
                if context.openDirectMessage != nil {
                    Section {
                        Button(action: message) {
                            Label {
                                Text(verbatim: design.text("src.matrix.assistant-card.copy.assistantCardCopies.message"))
                            } icon: {
                                Image(atum.symbol(.messageCircle))
                            }
                            .foregroundStyle(atum.color(.ink, scheme: scheme))
                            .frame(minHeight: 44)
                        }
                        .accessibilityIdentifier("company.bot.profile.message")
                    }
                    .listRowBackground(atum.color(.cell, scheme: scheme))
                }
                CompanyBotChatProfileSection(design: design, context: context, store: store)
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(atum.color(.ground, scheme: scheme).opacity(0.001))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    ChatPanelCloseButton(design: design, close: close)
                }
            }
            .navigationDestination(for: ChatPanelPolicy.Page.self) { page in
                if page == .companyBot {
                    CompanyBotProfileEditor(design: design, companyID: context.companyID, actions: context.actions,
                                            store: store, loadMatrixThumbnail: loadMatrixThumbnail)
                }
            }
        }
        .onChange(of: path) { old, new in
            guard new.count > old.count, let page = new.last else { return }
            height = ChatPanelHost.detent(ChatPanelPolicy.height(afterPushing: page,
                                                                 from: ChatPanelHost.height(height)))
        }
        .presentationDetents([.medium, .large], selection: $height)
        .presentationDragIndicator(.visible)
        .task { await context.actions.refresh(companyID: context.companyID) }
        .onChange(of: store.canEdit) { wasOwner, isOwner in
            if wasOwner && !isOwner { close() }
        }
        .onChange(of: store.companyID) { _, company in
            if company?.rawValue != context.companyID { close() }
        }
        .atumDesign(design)
        .accessibilityIdentifier("company.bot.profile.sheet")
    }
}
