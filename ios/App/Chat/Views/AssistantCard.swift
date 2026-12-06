import AtumChat
import AtumDesign
import AtumNativeAPI
import PhotosUI
import SwiftUI

/// The assistant's identity as the card draws it. It is one value for the
/// chat's info sheet and for Settings > Assistants, so both surfaces show the
/// same face, name, handle and primary role.
struct AssistantCardIdentity: Equatable {
    let roomID: String
    let name: String
    let title: String?
    /// The platform's bot handle stem when `/agents` advertises one, for
    /// hosts without the directory editor (AS-5); nil shows the exported
    /// "no handle" line rather than inventing one.
    let botHandle: String?
    let isPrimary: Bool
    let avatar: LiveProductAvatar?
    let matrixAvatarURI: String?
    let avatarSHA256: String?
    let avatarCandidates: [LiveProductRemoteArt]

    init(roomID: String, name: String, title: String? = nil, botHandle: String? = nil,
         isPrimary: Bool = false, avatar: LiveProductAvatar? = nil,
         matrixAvatarURI: String? = nil, avatarSHA256: String? = nil,
         avatarCandidates: [LiveProductRemoteArt] = []) {
        self.roomID = roomID
        self.name = name
        self.title = title
        self.botHandle = botHandle
        self.isPrimary = isPrimary
        self.avatar = avatar
        self.matrixAvatarURI = matrixAvatarURI
        self.avatarSHA256 = avatarSHA256
        self.avatarCandidates = avatarCandidates
    }

    var avatarPhotoURL: URL? {
        if case let .photo(url, _)? = avatar { return url }
        return nil
    }

    func homeRow(name: String? = nil) -> HomeRow {
        HomeRow(id: roomID, kind: isPrimary ? .atum : .assistant, name: name ?? self.name,
                avatarURL: avatarPhotoURL, matrixAvatarURL: matrixAvatarURI,
                avatarSHA256: avatarSHA256, avatarCandidates: avatarCandidates,
                mark: avatar?.agentMark)
    }
}

/// The one assistant card, mirrored from the desktop's card: face and name
/// (renamed where they stand), Message, bot handle, what it helps with, its
/// personality, where it lives, its model, pet, skills and routines. Every
/// text field saves when the person leaves it; there is no Save button and no
/// second editor. `entry` only decides whether the card is drawn in place or
/// pushed; `AssistantCardNavigation` keeps that answer testable.
struct AssistantCard: View {
    let design: LiveDesign
    let identity: AssistantCardIdentity
    let entry: AssistantCardEntry
    let definition: AssistantDefinitionActions?
    let models: AssistantModelActions?
    let home: AssistantHomeActions?
    /// Used only when a build has the pre-placement model editor and no
    /// conversation model actions (scripted runs).
    let modelDestinations: AssistantModelDestinationActions?
    let avatar: AssistantAvatarActions?
    let routines: AssistantRoutineActions?
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?
    let onMessage: (() -> Void)?
    /// Opens the Store on one shelf: Pet opens Pets and "Find more skills"
    /// opens Skills, as desktop's `openShelf` does. Nil in hosts without a
    /// Store, and then the card has no Pet row (desktop: no Store, no row).
    let onOpenStore: ((StoreSectionKind) -> Void)?
    /// The bot handle directory for this assistant (AS-5). Nil keeps the
    /// read-only handle line.
    let handles: AssistantHandleActions?
    /// Desktop's "Delete {name}…" (AS-4). Nil for the primary and in hosts
    /// that cannot reach the retire route.
    let retire: AssistantRetireActions?
    /// After the platform confirms the retirement: the host leaves the card.
    let onRetired: (() -> Void)?
    /// Opened from a "Rename…" entry: the name field takes focus at once.
    let startsRenaming: Bool
    /// W4-AH2: the chat's own options (its Background row) in the chat's info.
    let chatOptions: AnyView?

    @State private var snapshot: AgentDefinitionSnapshot?
    @State private var persona: AssistantPersona?
    @State private var loading = true
    @State private var loadFailed = false
    @State private var nameEdit: AssistantCardEdit
    @State private var whatEdit = AssistantCardEdit(saved: "")
    @State private var whoEdit = AssistantCardEdit(saved: "")
    @State private var instructionsEdit = AssistantCardEdit(saved: "")
    /// The About editor sheet is open, on this field (desktop `AboutEditor`'s
    /// `focus`): the personality from its row, the main field from Edit.
    @State private var aboutEditing: Field?
    /// The field focused inside the About editor, which has its own focus.
    @State private var editorFocus: Field?
    @State private var skillsExpanded = false
    @FocusState private var focused: Field?
    @State private var queued: [Field] = []
    @State private var writing = false
    /// The note band; each failure stays tied to its field until that edit
    /// is retried, resolved or discarded.
    @State private var saveBand = AssistantCardSaveBand<Field, Note>()
    /// A refused name shows with the name field, so it never hides another
    /// field's pending Retry in the band.
    @State private var nameRefusal: String?
    @State private var conflict: AgentDefinitionSnapshot?
    @State private var modelSnapshot: ManagedModelSnapshot?
    /// W4-Y2: what the Model row names, as the composer chip does (desktop
    /// #143): the Work model that answers, else the cloud's saved choice.
    /// These are reads only; opening the card writes nothing.
    @State private var modelDestination: ManagedModelDestinationSnapshot?
    @State private var modelWork: PhoneModelPickerWorkSelection?
    @State private var modelAccount = PhoneModelPickerAccount()
    /// The first load's reads have all answered; before that the row shows
    /// only a real face it remembers (`PhoneModelPickerProjection.shownChip`).
    @State private var modelFaceSettled = false
    @State private var modelDestinationReadState = PhoneModelPickerReadState.unavailable
    @State private var modelFaceReadLifetime = ModelPickerLifetime()
    @State private var modelPresented = false
    @State private var destinationsPresented = false
    @State private var routinesPresented = false
    @State private var photoItem: PhotosPickerItem?
    @State private var savingPhoto = false
    @State private var photoFailed = false
    @State private var photoSaved = false
    @State private var routineProbe: AgentRoutinesProbe?
    @State private var routineTask: Task<Void, Never>?
    @State private var routineTaskGeneration: UInt64 = 0
    @State private var routinePhase: AgentRoutinesProbe.Phase = .idle
    @State private var routineProbed = false
    /// The name's own width, so the place icon sits right after it.
    @State private var nameWidth: CGFloat?
    @State private var confirmsRetire = false
    @State private var retiring = false
    @State private var retireFailed = false
    /// Reference-backed mirror of `aiConsentAllowed` so in-flight async tasks
    /// and retry loops read live revocation across `await` suspension points.
    @State private var consentBox = ConsentBox()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The session is offline or in error: desktop's card caption
    /// "You're offline. You can edit once you're connected."
    @Environment(\.showsConnectionGlyph) private var offline
    @Environment(\.assistantPlaces) private var places
    @Environment(\.assistantCompanions) private var companions
    /// Desktop #145: without beta features "Find more skills" is greyed.
    @Environment(\.atumBetaFeatures) private var betaFeatures
    @Environment(\.atumAIProviderConsentAllowed) private var aiConsentAllowed
    @Environment(\.atumAllowAIProviderConsent) private var allowAIProviderConsent

    @MainActor
    private final class ConsentBox {
        private(set) var allowed = true
        private(set) var generation: UInt64 = 0
        private var onRevoke: [() -> Void] = []
        private var activeCancels: [UUID: () -> Void] = [:]

        func setAllowed(_ allowed: Bool) {
            let changed = self.allowed != allowed
            self.allowed = allowed
            if changed || !allowed {
                generation &+= 1
            }
            if !allowed {
                let hooks = onRevoke
                onRevoke.removeAll()
                for hook in hooks { hook() }
                let cancels = Array(activeCancels.values)
                activeCancels.removeAll()
                for cancel in cancels { cancel() }
            }
        }

        func registerWorkSelection(_ selection: PhoneModelPickerWorkSelection) {
            if !allowed {
                selection.retire()
                return
            }
            onRevoke.append { [weak selection] in selection?.retire() }
        }

        func registerCancel(_ id: UUID, _ cancel: @escaping () -> Void) {
            if !allowed {
                cancel()
                return
            }
            activeCancels[id] = cancel
        }

        func unregisterCancel(_ id: UUID) {
            activeCancels.removeValue(forKey: id)
        }
    }

    private var currentAIConsentAllowed: Bool { aiConsentAllowed && consentBox.allowed }

    private enum Field: Hashable {
        case name, what, who, instructions

        var persona: AssistantPersonaField? {
            switch self {
            case .name: nil
            case .what: .what
            case .who: .who
            case .instructions: .instructions
            }
        }

        init(_ field: AssistantPersonaField) {
            switch field {
            case .what: self = .what
            case .who: self = .who
            case .instructions: self = .instructions
            }
        }
    }

    private enum Note: Equatable {
        case saved
        case failed
        case changedElsewhere
        /// Desktop PR #95: one persona field changed elsewhere while it was
        /// being edited. The field shows the latest version; the other
        /// field's edits are kept.
        case personaConflict
    }

    init(design: LiveDesign, identity: AssistantCardIdentity, entry: AssistantCardEntry,
         definition: AssistantDefinitionActions?, models: AssistantModelActions?,
         home: AssistantHomeActions?, modelDestinations: AssistantModelDestinationActions?,
         avatar: AssistantAvatarActions?, routines: AssistantRoutineActions?,
         loadMatrixThumbnail: ((String, Int) async -> Data?)? = nil,
         onMessage: (() -> Void)? = nil, onOpenStore: ((StoreSectionKind) -> Void)? = nil,
         handles: AssistantHandleActions? = nil, retire: AssistantRetireActions? = nil,
         onRetired: (() -> Void)? = nil, startsRenaming: Bool = false, chatOptions: AnyView? = nil) {
        self.design = design
        self.identity = identity
        self.entry = entry
        self.definition = definition
        self.models = models
        self.home = home
        self.modelDestinations = modelDestinations
        self.avatar = avatar
        self.routines = routines
        self.loadMatrixThumbnail = loadMatrixThumbnail
        self.onMessage = onMessage
        self.onOpenStore = onOpenStore
        self.handles = handles
        self.retire = identity.isPrimary ? nil : retire
        self.onRetired = onRetired
        self.startsRenaming = startsRenaming
        self.chatOptions = chatOptions
        _nameEdit = State(initialValue: AssistantCardEdit(saved: identity.name,
                                                          requirement: .nonEmpty))
    }

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var copy: AssistantCardCopy { AssistantCardCopy(design: design) }

    /// An ambiguous persona (desktop's parser and a fence-aware one would
    /// disagree about its fields) is shown but not edited here. No exported
    /// copy says why yet, so the fields are simply read-only. Without third-party
    /// AI consent, persona/definition editing is also gated off (REL-B2 / OPT-3).
    private var editable: Bool {
        aiConsentAllowed && snapshot?.definition != nil && definition != nil && !loading
            && persona?.isAmbiguous != true
    }

    private var displayName: String {
        snapshot?.assistant.displayName ?? identity.name
    }

    private var capabilities: AssistantCardCapabilities {
        AssistantCardCapabilities(
            canMessage: onMessage != nil,
            persona: persona?.kind ?? .template,
            hasHome: home != nil,
            hasModel: models != nil || modelDestinations != nil,
            hasPet: AssistantCardLayout.showsPet(storeAvailable: onOpenStore != nil),
            hasSkills: AssistantCardLayout.showsSkills(count: skills.count),
            hasRoutines: routines != nil,
            canRetire: retire != nil
        )
    }

    private var rows: [AssistantCardRow] {
        AssistantCardLayout.rows(for: identity.isPrimary ? .primary : .other,
                                 capabilities: capabilities)
    }

    private var kit: AtumKit { design.kit }
    private var rowBackground: Color { atum.color(.cell, scheme: scheme) }

    var body: some View {
        // One system inset-grouped list, as Settings draws its pages (UX polish
        // P2, audit issue 6): the face and name head it on the ground, then
        // the card's groups with system headers, footers and row highlights.
        ScrollViewReader { proxy in
            List {
                Section {
                    header
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 0, leading: kit.space(.s4), bottom: 0, trailing: kit.space(.s4)))
                } footer: {
                    offlineCaption
                }
                if !aiConsentAllowed {
                    Section {
                        AIProviderConsentCard(design: design, placement: .chat,
                                              allow: allowAIProviderConsent)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                }
                band
                handleSection
                personaSection
                rowsSection
                if let chatOptions { chatOptions }
                retireSection
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(.compact)
            .contentMargins(.horizontal, kit.space(.s4), for: .scrollContent)
            // R17: Show companion needs the pet read even when the card has no Pet row.
            .observeAgentPet(companions.reader(identity.roomID))
            .onChange(of: retireFailed) { _, failed in
                // The failure line is the delete group's footer. A list builds
                // only what is on screen, and the confirmation leaves the delete
                // row wherever it was (often the last thing above the fold), so
                // bring its group to the middle: the line is then seen, not
                // just written below the fold.
                guard failed else { return }
                withMotion(.standard) { proxy.scrollTo(Self.retireRowID, anchor: .center) }
                AccessibilityNotification.Announcement(retireCopy.text(.agentRetireFailed)).post()
            }
        }
        .scrollContentBackground(.hidden)
        .background(atum.color(.ground, scheme: scheme))
        .phoneScreenName(entry == .settingsRoster
                         ? copy.text(.sheetLabel, [.text(identity.name)]) : "")
        .toolbar {
            // Only for the card's own fields. The handle editor's field has
            // its own focus, Cancel and Save, and return; this Done could not
            // end its editing, and on iOS 26 the floating bar sat over Save.
            ToolbarItemGroup(placement: .keyboard) {
                if let focused {
                    Button(copy.text(.undo)) {
                        revert(focused)
                        self.focused = nil
                    }
                    .accessibilityIdentifier("assistant.card.keyboard.revert")
                    Spacer()
                    Button(copy.text(.done)) { self.focused = nil }
                        .accessibilityIdentifier("assistant.card.keyboard.done")
                }
            }
        }
        .task { await load() }
        .task {
            // "Rename…": the field takes focus once the card has its name.
            guard startsRenaming else { return }
            try? await Task.sleep(for: .milliseconds(350))
            if aiConsentAllowed, definition?.rename != nil { focused = .name }
        }
        .alert(retireCopy.text(.agentRetireTitle, name: displayName), isPresented: $confirmsRetire) {
            Button(retireCopy.text(.agentCancel), role: .cancel) {}
            Button(retireCopy.text(.agentRetireConfirm), role: .destructive) { retireNow() }
                .accessibilityIdentifier("assistant.card.retire.confirm")
        } message: {
            Text(retireCopy.text(.agentRetireBody, name: displayName))
        }
        .onChange(of: aiConsentAllowed, initial: true) { _, allowed in
            consentBox.setAllowed(allowed)
            if !allowed {
                queued.removeAll()
                focused = nil
                editorFocus = nil
                confirmsRetire = false
                if aboutEditing != nil { aboutEditing = nil }
                if modelPresented { modelPresented = false }
                if destinationsPresented { destinationsPresented = false }
                modelFaceReadLifetime.retire()
                if modelDestinations?.bootstrapStore == nil {
                    modelWork?.retire()
                }
                modelWork = nil
            }
        }
        .onChange(of: photoItem) { _, item in
            if let item { loadPhoto(item) }
        }
        .onChange(of: focused) { old, new in
            guard let old, old != new else { return }
            enqueue(old)
        }
        .onDisappear {
            modelFaceReadLifetime.retire()
            if modelDestinations?.bootstrapStore == nil {
                modelWork?.retire()
            }
            modelWork = nil
            routineTask?.cancel()
            routineTask = nil
            routineProbe?.cancel()
            routineProbed = false
            routinePhase = .idle
            enqueueAllDirty()
        }
        .onChange(of: modelPresented || destinationsPresented) { _, open in
            if !open { Task { await loadModelFace() } }
        }
        .onChange(of: modelShown) { _, shown in
            if let shown, currentAIConsentAllowed, modelDestinations?.isCurrent() ?? models?.isCurrent() ?? false {
                let effort = PhoneModelPickerProjection.chipEffort(shown, offer: modelSnapshot)
                let machines: [WorkPlanMachine]? = if case let .work(face) = shown {
                    effectiveModelWork?.value?.planMachines[face.plan]
                } else { nil }
                let revision: Int64? = if case .work = shown {
                    effectiveModelWork?.value?.snapshot?.revision
                } else {
                    modelDestination?.revision ?? modelSnapshot?.revision
                }
                ModelNameMemory.remember(shown, effort: effort, machines: machines,
                                         selectionRevision: revision, for: modelFaceKey)
            }
        }
        // On the card, not its lazily built About row, so scrolling never
        // tears the editor down.
        .atumSheet(isPresented: Binding(get: { aboutEditing != nil },
                                        set: { if !$0 { aboutEditing = nil } }),
                   onDismiss: closeAboutEditor) {
            if let persona { aboutEditor(persona) }
        }
        .atumSheet(isPresented: $modelPresented) {
            NavigationStack {
                if let models {
                    PhoneConversationModelPicker(
                        design: design,
                        actions: gatedModels(models),
                        destinations: modelDestinations.map(gatedDestinations),
                        initialSnapshot: modelSnapshot,
                        initialDestination: modelDestination,
                        onSnapshot: { value in
                            ModelNameMemory.remember(value, for: modelFaceKey)
                            modelSnapshot = value
                        },
                        onDestination: { value in modelDestination = value },
                        accountState: effectiveModelAccount,
                        sharedWork: effectiveModelWork
                    )
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(copy.text(.done)) { modelPresented = false }
                        }
                    }
                }
            }
        }
        .atumSheet(isPresented: $destinationsPresented) {
            NavigationStack {
                if let modelDestinations {
                    PhoneModelDestinationsPicker(design: design, actions: gatedDestinations(modelDestinations))
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(copy.text(.done)) { destinationsPresented = false }
                            }
                        }
                }
            }
        }
        .atumSheet(isPresented: $routinesPresented) {
            NavigationStack {
                if let routines {
                    AssistantRoutinesView(design: design, assistantName: displayName,
                                          actions: routines)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(copy.text(.done)) { routinesPresented = false }
                            }
                        }
                }
            }
            .environment(\.atumAIProviderConsentAllowed, aiConsentAllowed)
            .environment(\.atumAllowAIProviderConsent, allowAIProviderConsent)
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: kit.space(.s2)) {
            avatarBlock
            nameField
            if let title = identity.title, !title.isEmpty {
                Text(verbatim: title)
                    .font(.subheadline)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .multilineTextAlignment(.center)
            }
            if saveBand.note == .saved {
                Label(copy.text(.saved), image: atum.symbol(.checkCircle))
                    .font(.footnote)
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .accessibilityIdentifier("assistant.card.saved")
            }
            Text(copy.text(.privacy, [.text(displayName)]))
                .font(.footnote)
                .foregroundStyle(atum.color(.soft, scheme: scheme))
                .multilineTextAlignment(.center)
            if let onMessage {
                // Desktop's card pill: a quiet capsule with the chat glyph.
                Button(action: onMessage) {
                    HStack(spacing: kit.space(.s2)) {
                        Image(atum.symbol(.messageCircle))
                            .accessibilityHidden(true)
                        Text(copy.text(.message))
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .padding(.horizontal, kit.space(.s4))
                    .frame(minHeight: 36)
                    .background(atum.kitColor(.fillQuiet, scheme: scheme), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("assistant.card.message")
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var avatarBlock: some View {
        let face = HomeAvatar(row: identity.homeRow(name: displayName), size: 88,
                              loadMatrixThumbnail: loadMatrixThumbnail)
        if let avatar, aiConsentAllowed, !savingPhoto {
            PhotosPicker(selection: $photoItem, matching: .images) {
                face.overlay(alignment: .bottom) {
                    Text(copy.text(.avatarBand))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(atum.color(.onInk, scheme: scheme))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(atum.color(.ink, scheme: scheme).opacity(0.72),
                                    in: Capsule())
                        .padding(.bottom, 4)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(copy.text(.avatarLabel, [.text(displayName)]))
            .accessibilityIdentifier("assistant.card.photo")
        } else {
            face
                .overlay {
                    if savingPhoto { ProgressView().controlSize(.small) }
                }
        }
        if identity.avatarPhotoURL != nil, avatar != nil {
            Button(copy.text(.photoRemove)) {
                guard currentAIConsentAllowed else { return }
                Task { @MainActor in
                    guard currentAIConsentAllowed else { return }
                    await savePhoto(nil)
                }
            }
            .font(.footnote)
            .foregroundStyle(atum.color(.soft, scheme: scheme))
            // Its own target inside the header row (a list row runs every
            // default-style button it holds).
            .buttonStyle(.borderless)
            .disabled(savingPhoto || !aiConsentAllowed)
            .accessibilityIdentifier("assistant.card.photo.remove")
        }
        if photoFailed {
            Text(copy.text(.photoError))
                .font(.footnote)
                .foregroundStyle(atum.color(.danger, scheme: scheme))
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("assistant.card.photo.failed")
        } else if photoSaved {
            Text(copy.text(.saved))
                .font(.footnote)
                .foregroundStyle(atum.color(.muted, scheme: scheme))
                .accessibilityIdentifier("assistant.card.photo.saved")
        }
    }

    private var nameField: some View {
        VStack(spacing: 4) {
            nameRow
            if let nameRefusal {
                Text(verbatim: nameRefusal)
                    .font(.footnote)
                    .foregroundStyle(atum.color(.danger, scheme: scheme))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("assistant.card.name-refused")
            }
        }
    }

    /// Desktop's card name with the place beside it (`assistant-card.tsx:404,467`).
    /// Without a settled place the name field keeps its full width.
    private var nameRow: some View {
        let place = places.place(identity.roomID)
        // The field's own horizontal padding on both sides, and a caret's room.
        let fieldWidth: CGFloat = if place != nil, let nameWidth {
            nameWidth + kit.space(.s3) * 2 + 4
        } else {
            .infinity
        }
        return HStack(spacing: kit.space(.s1)) {
            nameInput
                .frame(maxWidth: fieldWidth)
            if let place {
                AgentPlaceGlyph(place: place, design: design, spoken: true, identifier: "assistant.card.place")
            }
        }
        .frame(maxWidth: .infinity)
        .background {
            Text(verbatim: nameEdit.draft.isEmpty ? displayName : nameEdit.draft)
                .font(.title2.weight(.semibold))
                .fixedSize()
                .hidden()
                .accessibilityHidden(true)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { nameWidth = $0 }
        }
        .agentPlaceRead(roomID: identity.roomID)
    }

    private var nameInput: some View {
        TextField("", text: $nameEdit.draft)
            .focused($focused, equals: .name)
            .font(.title2.weight(.semibold))
            .multilineTextAlignment(.center)
            .foregroundStyle(atum.color(.ink, scheme: scheme))
            .textInputAutocapitalization(.words)
            .autocorrectionDisabled()
            .submitLabel(.done)
            .onSubmit { focused = nil }
            .disabled(!aiConsentAllowed || definition?.rename == nil || snapshot == nil)
            .padding(.horizontal, kit.space(.s3))
            .padding(.vertical, 6)
            .background {
                RoundedRectangle(cornerRadius: kit.phoneRadius(.sm), style: .continuous)
                    .fill(focused == .name ? atum.color(.cell, scheme: scheme) : .clear)
            }
            .accessibilityLabel(copy.text(.nameLabel, [.text(displayName)]))
            .accessibilityIdentifier("assistant.card.name")
    }

    @ViewBuilder private var offlineCaption: some View {
        if offline {
            Text(copy.text(.offline))
                .font(.footnote)
                .foregroundStyle(atum.color(.soft, scheme: scheme))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("assistant.card.offline")
        }
    }

    // MARK: Persona

    @ViewBuilder private var band: some View {
        switch saveBand.note {
        case .failed:
            noteBand(text: copy.text(.saveFailed), retry: true,
                     identifier: "assistant.card.save-failed")
        case .changedElsewhere:
            noteBand(text: copy.text(.changedElsewhere, [.text(displayName)]), retry: true,
                     identifier: "assistant.card.changed-elsewhere")
        case .personaConflict:
            // With Retry only when a newer draft is being held over the
            // other device's version.
            noteBand(text: copy.text(.personaConflict),
                     retry: saveBand.retryField.map(saveBand.isHeld) ?? false,
                     identifier: "assistant.card.persona-conflict")
        case .saved, nil:
            EmptyView()
        }
    }

    private func noteBand(text: String, retry: Bool, identifier: String) -> some View {
        Section {
            HStack(spacing: kit.space(.s2)) {
                Image(atum.symbol(.alertCircle))
                    .accessibilityHidden(true)
                Text(verbatim: text)
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: kit.space(.s2))
                if retry {
                    Button(copy.text(.retry)) { self.retry() }
                        .font(.footnote.weight(.semibold))
                        .buttonStyle(.borderless)
                        .disabled(!aiConsentAllowed)
                }
            }
            .foregroundStyle(atum.color(.danger, scheme: scheme))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(identifier)
        }
        .listRowBackground(rowBackground)
    }

    /// About (desktop agent card revamp 2026-11-28, `about-section.tsx`):
    /// what it helps with as up to three lines of plain text, and its
    /// personality as a row. Edit, or the row, opens the About editor with
    /// the persona's fields; the raw text only ever appears there.
    @ViewBuilder private var personaSection: some View {
        if loadFailed, snapshot == nil {
            Section {
                VStack(alignment: .leading, spacing: kit.space(.s2)) {
                    Text(copy.text(.loadFailed, [.text(displayName)]))
                        .font(.subheadline)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                    Button(copy.text(.retry)) { Task { await loadDefinition(force: true) } }
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.borderless)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, kit.space(.s1))
            } header: {
                aboutHeader(showsEdit: false)
            }
            .listRowBackground(rowBackground)
        } else if let persona {
            Section {
                aboutSummary(persona)
                personalityRow
            } header: {
                aboutHeader(showsEdit: true)
            } footer: {
                if (loading && snapshot == nil) || (snapshot?.definition == nil && !loading && !loadFailed) {
                    VStack(alignment: .leading, spacing: kit.space(.s2)) {
                        if loading, snapshot == nil {
                            ProgressView().controlSize(.small)
                        }
                        if snapshot?.definition == nil, !loading, !loadFailed {
                            Text(copy.text(.setupRowNotReady))
                                .accessibilityIdentifier("assistant.card.setup")
                        }
                    }
                }
            }
            .listRowBackground(rowBackground)
        }
    }

    /// "About" with its Edit action (desktop `atum-settings-section-head`).
    private func aboutHeader(showsEdit: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: kit.space(.s2)) {
            Text(copy.text(.sectionAbout))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: kit.space(.s2))
            if showsEdit {
                Button(copy.text(.aboutEdit)) { openAboutEditor(on: mainField) }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .buttonStyle(.borderless)
                    .disabled(!editable)
                    .accessibilityIdentifier("assistant.card.about.edit")
            }
        }
        .textCase(nil)
    }

    /// The summary, or "Not set yet." quietly (desktop `data-empty`).
    private func aboutSummary(_ persona: AssistantPersona) -> some View {
        let summary = AssistantAboutSummary.text(persona)
        return Text(verbatim: summary.isEmpty ? copy.text(.aboutEmpty) : summary)
            .foregroundStyle(summary.isEmpty ? atum.color(.soft, scheme: scheme)
                                             : atum.color(.ink, scheme: scheme))
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 6 : 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, kit.space(.s1))
            .accessibilityIdentifier("assistant.card.about")
    }

    /// Personality and its value; it opens the editor on the personality.
    private var personalityRow: some View {
        Button {
            openAboutEditor(on: .who)
        } label: {
            HStack(spacing: kit.space(.s2)) {
                Text(copy.text(.personality))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                Spacer(minLength: kit.space(.s2))
                Text(whoValue)
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .lineLimit(1)
                Image(atum.symbol(.chevronRight))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .disabled(!editable)
        .accessibilityLabel(Text(verbatim: copy.text(.personality) + ", " + whoValue))
        .accessibilityIdentifier("assistant.card.personality")
    }

    private var whoValue: String {
        let value = whoEdit.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? copy.text(.personalityEmpty) : value
    }

    /// A hand-written persona's main field is its Instructions.
    private var mainField: Field { persona?.kind == .custom ? .instructions : .what }

    private func openAboutEditor(on field: Field) {
        focused = nil
        aboutEditing = field
    }

    /// Closing, by Done or otherwise, keeps what was typed (desktop): each
    /// field still holding an unsent edit saves. A field whose save already
    /// failed waits for the band's Retry instead of retrying on its own.
    private func closeAboutEditor() {
        aboutEditing = nil
        editorFocus = nil
        let failed = Set(saveBand.failures.map(\.field))
        for (field, edit) in [(Field.what, whatEdit), (.who, whoEdit), (.instructions, instructionsEdit)]
        where edit.isDirty && !failed.contains(field) {
            enqueue(field)
        }
    }

    private func aboutEditor(_ persona: AssistantPersona) -> some View {
        let custom = persona.kind == .custom
        return AboutEditor(
            design: design,
            title: copy.text(.editorTitle, [.text(displayName)]),
            mainLabel: custom ? copy.text(.instructions) : copy.text(.editorWhat, [.text(displayName)]),
            mainField: custom ? .instructions : .what,
            main: custom ? $instructionsEdit.draft : $whatEdit.draft,
            who: $whoEdit.draft,
            longPersona: AssistantPersonaPolicy.exceedsContextBudget(snapshot?.definition?.soul ?? ""),
            editable: editable,
            start: aboutEditing ?? (custom ? .instructions : .what),
            focusChanged: { old, new in
                editorFocus = new
                if let old, old != new { enqueue(old) }
            },
            revert: { revert($0) },
            close: { aboutEditing = nil }
        )
    }

    /// The About editor (desktop `AboutEditor`): a tall sheet titled "About
    /// {name}" with what it helps with (or, for a hand-written persona, its
    /// whole Instructions) and its personality, the quiet length hint under
    /// the main field and the footnote at its foot. Leaving a field saves;
    /// Undo on the keyboard puts back what was saved; closing keeps typing.
    private struct AboutEditor: View {
        let design: LiveDesign
        let title: String
        let mainLabel: String
        let mainField: Field
        @Binding var main: String
        @Binding var who: String
        let longPersona: Bool
        let editable: Bool
        let start: Field
        let focusChanged: (Field?, Field?) -> Void
        let revert: (Field) -> Void
        let close: () -> Void

        @FocusState private var focused: Field?
        @Environment(\.colorScheme) private var scheme
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize

        private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
        private var copy: AssistantCardCopy { AssistantCardCopy(design: design) }

        var body: some View {
            NavigationStack {
                ScrollViewReader { proxy in
                Form {
                    Section {
                        TextField(copy.text(.purposePlaceholder), text: $main, axis: .vertical)
                            .lineLimit(lines(8...24))
                            .focused($focused, equals: mainField)
                            .disabled(!editable)
                            .foregroundStyle(atum.color(.ink, scheme: scheme))
                            .accessibilityIdentifier(mainField == .instructions ? "assistant.card.instructions"
                                                                                : "assistant.card.purpose")
                    } header: {
                        Text(verbatim: mainLabel).textCase(nil)
                    } footer: {
                        if longPersona {
                            // Desktop's quiet length hint, under the main field.
                            Text(copy.text(.longPersona))
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("assistant.card.long-persona")
                        }
                    }
                    Section {
                        TextField(copy.text(.personalityPlaceholder), text: $who, axis: .vertical)
                            .lineLimit(lines(2...8))
                            .focused($focused, equals: .who)
                            .disabled(!editable)
                            .foregroundStyle(atum.color(.ink, scheme: scheme))
                            .accessibilityIdentifier("assistant.card.personality.field")
                            .id(Field.who)
                    } header: {
                        Text(copy.text(.personality)).textCase(nil)
                    } footer: {
                        Text(copy.text(.footnote))
                    }
                }
                .scrollContentBackground(.hidden)
                .background(atum.color(.ground, scheme: scheme))
                .task {
                    // The field it was opened for, once the sheet has settled.
                    // The form is lazy: at the accessibility sizes the
                    // personality field is below the fold and not built, so
                    // it is brought into view first or it cannot take focus.
                    guard editable else { return }
                    try? await Task.sleep(for: .milliseconds(350))
                    if start == .who {
                        proxy.scrollTo(Field.who, anchor: .top)
                        try? await Task.sleep(for: .milliseconds(150))
                    }
                    focused = start
                }
                .navigationTitle(Text(verbatim: title))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(copy.text(.done)) {
                            focused = nil
                            close()
                        }
                        .accessibilityIdentifier("assistant.card.about.done")
                    }
                    ToolbarItemGroup(placement: .keyboard) {
                        if let focused {
                            Button(copy.text(.undo)) {
                                revert(focused)
                                self.focused = nil
                            }
                            .accessibilityIdentifier("assistant.card.keyboard.revert")
                            Spacer()
                            Button(copy.text(.done)) { self.focused = nil }
                                .accessibilityIdentifier("assistant.card.keyboard.done")
                        }
                    }
                }
                }
            }
            .presentationDetents([.large])
            .onChange(of: focused) { old, new in focusChanged(old, new) }
        }

        /// At the accessibility sizes a field stops at four lines and scrolls
        /// its own text, so a drag still reaches the form (PR #110, AX5). The
        /// lower bound is capped too: the main field asks for 8...24, and
        /// `8...4` is an invalid range that trapped the app when the editor
        /// opened at an accessibility size (r19 hosted, ChatInfoUITests AX5).
        private func lines(_ lines: ClosedRange<Int>) -> ClosedRange<Int> {
            guard dynamicTypeSize.isAccessibilitySize else { return lines }
            return min(lines.lowerBound, 4)...min(lines.upperBound, 4)
        }
    }

    // MARK: Rows

    /// Where it lives, its model, pet, skills and routines: one group. Each
    /// row draws its own 16 pt inset and 52 pt height (the home row is drawn by
    /// `AssistantHomeCardControl`), so the group's rows match.
    @ViewBuilder private var rowsSection: some View {
        let rows = visibleRows
        if !rows.isEmpty || petVisibilityShown != nil {
            Section {
                ForEach(rows, id: \.self) { row in
                    rowView(row)
                }
                // Without a Store there is no Pet row; Show companion still is.
                if !rows.contains(.pet) { petVisibleRow }
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(rowBackground)
        }
    }

    /// The header draws the face, name and Message; the persona section draws
    /// its fields. Only the remaining rows belong in the grouped cell.
    private var visibleRows: [AssistantCardRow] {
        rows.filter { row in
            switch row {
            case .home, .model, .pet, .skills, .routines: true
            case .photo, .name, .message, .handle, .purpose, .personality, .instructions, .retire:
                false
            }
        }
    }

    @ViewBuilder private func rowView(_ row: AssistantCardRow) -> some View {
        switch row {
        case .photo, .name, .message, .retire:
            EmptyView()
        case .handle:
            EmptyView()
        case .purpose:
            EmptyView()
        case .personality:
            EmptyView()
        case .instructions:
            EmptyView()
        case .home:
            if let home {
                AssistantHomeCardControl(design: design, assistantName: displayName, actions: home)
            }
        case .model:
            modelRow
        case .pet:
            petRow
            petVisibleRow
        case .skills:
            skillsRow
        case .routines:
            routinesRow
        }
    }

    private var handleRow: some View {
        HStack(spacing: kit.space(.s2)) {
            Text(AssistantCardStandaloneCopy.botName(design))
                .foregroundStyle(atum.color(.ink, scheme: scheme))
            Spacer(minLength: kit.space(.s2))
            if let handle = identity.botHandle, !handle.isEmpty {
                Text(verbatim: "@" + handle)
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .textSelection(.enabled)
                    .accessibilityIdentifier("assistant.card.handle")
            } else {
                Text(AssistantCardStandaloneCopy.botNone(design))
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .accessibilityIdentifier("assistant.card.handle")
            }
        }
        .frame(minHeight: 52)
        .padding(.horizontal, kit.space(.s4))
    }

    private func gatedModels(_ base: AssistantModelActions) -> AssistantModelActions {
        let box = consentBox
        let baseSave = base.save
        let baseCurrent = base.isCurrent
        return AssistantModelActions(
            matrixAccountID: base.matrixAccountID,
            read: base.read,
            save: { snapshot, model, effort, requestID, workFence, gate in
                guard box.allowed else { return .failed }
                let saveGeneration = box.generation
                let id = UUID()
                let work = Task { @MainActor in
                    await baseSave(snapshot, model, effort, requestID, workFence) {
                        gate() && box.allowed && box.generation == saveGeneration
                    }
                }
                box.registerCancel(id) { work.cancel() }
                defer { box.unregisterCancel(id) }
                let result = await withTaskCancellationHandler {
                    await work.value
                } onCancel: {
                    work.cancel()
                }
                guard box.allowed && box.generation == saveGeneration else { return .failed }
                return result
            },
            faceKey: base.faceKey,
            isCurrent: { baseCurrent() && box.allowed }
        )
    }

    private func gatedDestinations(_ base: AssistantModelDestinationActions) -> AssistantModelDestinationActions {
        let box = consentBox
        let wrappedSubscriptions = base.subscriptions.map { subs in
            let wrappedTraining = subs.training.map { training in
                ChatGPTTrainingActions(
                    read: training.read,
                    confirm: { connectionID, isSelectionCurrent in
                        guard box.allowed else { return .unavailable }
                        let saveGeneration = box.generation
                        let result = await training.confirm(connectionID) {
                            isSelectionCurrent() && box.allowed && box.generation == saveGeneration
                        }
                        guard box.allowed && box.generation == saveGeneration else { return .unavailable }
                        return result
                    }
                )
            }
            let subsSave = subs.save
            return AssistantSubscriptionActions(
                read: subs.read,
                save: { snapshot, source, model, effort, requestID, consent, gate in
                    guard box.allowed else { return .cancelled }
                    let saveGeneration = box.generation
                    let id = UUID()
                    let work = Task { @MainActor in
                        await subsSave(snapshot, source, model, effort, requestID, consent) {
                            gate() && box.allowed && box.generation == saveGeneration
                        }
                    }
                    box.registerCancel(id) { work.cancel() }
                    defer { box.unregisterCancel(id) }
                    let result = await withTaskCancellationHandler {
                        await work.value
                    } onCancel: {
                        work.cancel()
                    }
                    guard box.allowed && box.generation == saveGeneration else { return .cancelled }
                    return result
                },
                training: wrappedTraining,
                makeConnectionsPoll: subs.makeConnectionsPoll
            )
        }
        let wrappedMakeWorkSelection: (@MainActor () -> PhoneModelPickerWorkSelection?)? = base.makeWorkSelection.map { make in
            { @MainActor () -> PhoneModelPickerWorkSelection? in
                guard box.allowed, let selection = make() else { return nil }
                box.registerWorkSelection(selection)
                return selection
            }
        }
        let destSave = base.save
        let baseCurrent = base.isCurrent
        return AssistantModelDestinationActions(
            matrixAccountID: base.matrixAccountID,
            isCurrent: { baseCurrent() && box.allowed },
            read: base.read,
            readOffer: base.readOffer,
            save: { snapshot, destination, model, effort, requestID in
                guard box.allowed else { return .cancelled }
                let saveGeneration = box.generation
                let id = UUID()
                let work = Task { @MainActor in
                    await destSave(snapshot, destination, model, effort, requestID)
                }
                box.registerCancel(id) { work.cancel() }
                defer { box.unregisterCancel(id) }
                let result = await withTaskCancellationHandler {
                    await work.value
                } onCancel: {
                    work.cancel()
                }
                guard box.allowed && box.generation == saveGeneration else { return .cancelled }
                return result
            },
            subscriptions: wrappedSubscriptions,
            makeWorkSelection: wrappedMakeWorkSelection,
            faceKey: base.faceKey,
            bootstrapStore: base.bootstrapStore,
            agentPrincipal: base.agentPrincipal
        )
    }

    private var effectiveModelAccount: PhoneModelPickerAccount {
        modelDestinations?.bootstrapStore?.accountState ?? modelAccount
    }

    private var effectiveModelWork: PhoneModelPickerWorkSelection? {
        guard currentAIConsentAllowed else { return nil }
        if let modelWork, modelWork.value != nil { return modelWork }
        if let store = modelDestinations?.bootstrapStore, let principal = modelDestinations?.agentPrincipal {
            return store.sharedWorkSelection(for: principal)
        }
        return modelWork
    }

    @ViewBuilder private var modelRow: some View {
        if models != nil || modelDestinations != nil {
            Button {
                guard currentAIConsentAllowed else { return }
                if models != nil { modelPresented = true } else { destinationsPresented = true }
            } label: {
                cardRow(label: AssistantCardStandaloneCopy.model(design), value: modelValue)
            }
            .disabled(!aiConsentAllowed)
            .accessibilityIdentifier("assistant.card.model")
        }
    }

    /// The same face as the composer chip (`PhoneModelPickerProjection.shownChip`):
    /// never a default or a guess while the reads are in flight.
    private var modelShown: PhoneModelPickerProjection.ChipShown? {
        let work = effectiveModelWork?.value
        let answeringWork = currentAIConsentAllowed ? PhoneModelPickerProjection.answeringWork(work) : nil
        let workFace = PhoneModelPickerProjection.workFace(answeringWork,
                                                           reported: effectiveModelAccount.value?.workPlanHandoffs ?? [],
                                                           state: work)
        let cloud = PhoneModelPickerProjection.chip(pick: nil, destination: modelDestination,
                                                    offer: modelSnapshot, account: effectiveModelAccount.value,
                                                    names: ModelNameMemory.names(for: modelFaceKey))
        let settled = modelFaceSettled && modelDestinationReadState != .loading && modelDestinationReadState != .failed
            && PhoneModelPickerProjection.cloudSelectionConfirmed(work: work,
                                                                  expectsWork: modelDestinations?.makeWorkSelection != nil)
        let remembered: PhoneModelPickerProjection.ChipShown? = {
            guard let face = ModelNameMemory.face(for: modelFaceKey) else { return nil }
            if case .work = face, !currentAIConsentAllowed { return nil }
            return face
        }()
        return PhoneModelPickerProjection.shownChip(settled: settled, picked: false, work: workFace,
                                                    cloud: cloud, remembered: remembered,
                                                    destinationIsRemembered: modelDestination != nil
                                                        && modelDestinationReadState == .unavailable)
    }

    private var modelValue: String? { modelShown?.name }

    private var modelFaceKey: ModelNameMemory.Scope? { modelDestinations?.faceKey ?? models?.faceKey }

    /// Desktop's Pet row: "Pet · {name}", or "Choose" when this assistant
    /// has no pet to show; it opens the Store's Pets shelf.
    private var petRow: some View {
        let reader = companions.reader(identity.roomID)
        let petName = reader?.value?.companion?.name
        return Button {
            onOpenStore?(.pets)
        } label: {
            cardRow(label: copy.text(.pet), value: petName ?? copy.text(.petChoose))
        }
        .disabled(onOpenStore == nil)
        .accessibilityIdentifier("assistant.card.pet")
        .observeAgentPet(reader)
    }

    /// R17: desktop's "Show companion" checkbox (`pet/popover.tsx:177`). The
    /// phone has no in-chat picker, so the card carries it: a Hide from the
    /// companion's menu is undone here. It saves the account's binding, the
    /// same one every device reads.
    private var petVisibilityShown: Bool? {
        companions.reader(identity.roomID).flatMap { $0.requestedShown ?? $0.visibility?.shown }
    }

    @ViewBuilder private var petVisibleRow: some View {
        if let reader = companions.reader(identity.roomID), let shown = petVisibilityShown {
            VStack(alignment: .leading, spacing: kit.space(.s1)) {
                Toggle(isOn: Binding(get: { shown }, set: { next in
                    guard currentAIConsentAllowed else { return }
                    Task { @MainActor in
                        guard currentAIConsentAllowed else { return }
                        await reader.setShown(next)
                    }
                })) {
                    Text(design.text(AgentPetCopyKey.visible.rawValue))
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                }
                .disabled(reader.requestedShown != nil || !aiConsentAllowed)
                .accessibilityIdentifier("assistant.card.pet.visible")
                if let failure = reader.writeFailure {
                    Text(design.text(AgentPetCopyKey.failure(failure).rawValue))
                        .font(.footnote)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("assistant.card.pet.failure")
                }
            }
            .frame(minHeight: 52)
            .padding(.horizontal, kit.space(.s4))
        }
    }

    private var skills: [PortableSkillReference] {
        snapshot?.definition?.skills ?? []
    }

    /// Desktop's "Skills · N" row, drawn only when there are skills: the
    /// value is the count alone, the names read as people say them
    /// (`skillLabel`), and "Find more skills" opens the Skills shelf.
    /// `skillsLabel` ("Skills, 3") is the row's accessibility label, as on
    /// desktop, never its visible value.
    @ViewBuilder private var skillsRow: some View {
        Button {
            withMotion(.standard) { skillsExpanded.toggle() }
        } label: {
            cardRow(label: copy.text(.skills), value: "\(skills.count)")
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(design.text(AssistantCardCopyKey.skillsLabel.rawValue,
                                        arguments: [.number(Int64(skills.count))]))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("assistant.card.skills")
        if skillsExpanded {
            ForEach(skills, id: \.name) { skill in
                Text(verbatim: AssistantSkillLabel.label(skill.name))
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.horizontal, kit.space(.s4))
            }
            if let onOpenStore, betaFeatures {
                // Desktop #145 (`skills-popover.tsx`): the assistant's skills
                // stay listed. REL-B1: without beta features there is no
                // "Find more skills" row (the Skills shelf would only say
                // "Coming soon").
                Button { onOpenStore(.skills) } label: {
                    HStack(spacing: kit.space(.s2)) {
                        Text(copy.text(.findSkills))
                        Spacer(minLength: kit.space(.s2))
                        Image(atum.symbol(.arrowUpRight))
                            .foregroundStyle(atum.color(.muted, scheme: scheme))
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .padding(.horizontal, kit.space(.s4))
                    .contentShape(Rectangle())
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .accessibilityLabel(copy.text(.findSkills))
                .accessibilityIdentifier("assistant.card.skills.find")
            }
        }
    }

    @ViewBuilder private var routinesRow: some View {
        if let routines {
            Button { routinesPresented = true } label: {
                cardRow(label: copy.text(.routines), value: routineStatus)
            }
            .accessibilityIdentifier("assistant.card.routines")
            .onAppear { startRoutineProbe(using: routines) }
        }
    }

    /// One line at ordinary sizes. At the accessibility sizes the value moves
    /// under its label and wraps, so neither is clipped.
    private func cardRow(label: String, value: String?) -> some View {
        HStack(spacing: kit.space(.s2)) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: kit.space(.s1)) {
                    Text(label)
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                    if let value, !value.isEmpty {
                        Text(verbatim: value)
                            .font(.footnote)
                            .foregroundStyle(atum.color(.soft, scheme: scheme))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: kit.space(.s2))
            } else {
                Text(label)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                Spacer(minLength: kit.space(.s2))
                if let value, !value.isEmpty {
                    Text(verbatim: value)
                        .font(.footnote)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .lineLimit(1)
                }
            }
            Image(atum.symbol(.chevronRight))
                .font(.footnote.weight(.semibold))
                .foregroundStyle(atum.color(.muted, scheme: scheme))
                .accessibilityHidden(true)
        }
        .frame(minHeight: 52)
        .padding(.horizontal, kit.space(.s4))
        .contentShape(Rectangle())
    }

    // MARK: Load and save

    @MainActor private func load() async {
        loading = true
        await loadDefinition(force: false)
        loading = false
        await loadModel()
    }

    @MainActor private func loadDefinition(force: Bool) async {
        guard let definition, force || snapshot == nil, !loadFailed || force else {
            if definition == nil {
                persona = AssistantPersonaPolicy.parse("", primary: identity.isPrimary)
            }
            return
        }
        loadFailed = false
        switch await definition.read() {
        case let .value(value):
            apply(value)
        case .failed:
            loadFailed = true
            if snapshot == nil {
                persona = AssistantPersonaPolicy.parse("", primary: identity.isPrimary)
            }
        }
    }

    @MainActor private func loadModel() async {
        if let store = modelDestinations?.bootstrapStore, let principal = modelDestinations?.agentPrincipal,
           let modelDestinations {
            await loadModelFace()
            guard currentAIConsentAllowed, modelDestinations.isCurrent(), !Task.isCancelled else { return }
            if let offer = store.entry(for: principal)?.offer,
               offer.revision >= modelSnapshot?.revision ?? .min {
                ModelNameMemory.remember(offer, for: modelFaceKey)
                modelSnapshot = offer
            }
            modelFaceSettled = true
            return
        }
        async let work: Void = loadModelFace()
        if let models, modelSnapshot == nil, case let .value(value) = await models.read(),
           currentAIConsentAllowed, models.isCurrent(), !Task.isCancelled,
           value.revision >= modelSnapshot?.revision ?? .min {
            ModelNameMemory.remember(value, for: modelFaceKey)
            modelSnapshot = value
        }
        await work
        if !Task.isCancelled, currentAIConsentAllowed, modelDestinations?.isCurrent() ?? models?.isCurrent() ?? true {
            modelFaceSettled = true
        }
    }

    /// The destination, Work selection and (when either names a plan's
    /// model) the account catalog, so the row names what answers. Reads only.
    @MainActor private func loadModelFace() async {
        guard currentAIConsentAllowed, let modelDestinations, modelDestinations.isCurrent(),
              !Task.isCancelled, let token = modelFaceReadLifetime.beginLoad() else { return }
        defer { modelFaceReadLifetime.endLoad(token) }
        if let store = modelDestinations.bootstrapStore, let principal = modelDestinations.agentPrincipal {
            if let cached = store.entry(for: principal) {
                if let cachedOffer = cached.offer, cachedOffer.revision >= modelSnapshot?.revision ?? .min {
                    ModelNameMemory.remember(cachedOffer, for: modelFaceKey)
                    modelSnapshot = cachedOffer
                }
                if let cachedDest = cached.destination, cachedDest.revision >= modelDestination?.revision ?? .min {
                    modelDestination = cachedDest
                }
                modelDestinationReadState = cached.destinationState
                modelWork = store.sharedWorkSelection(for: principal)
            }
            let entry = await store.bootstrap(for: principal, force: false)
            guard currentAIConsentAllowed, modelDestinations.isCurrent(),
                  modelFaceReadLifetime.isCurrentLoad(token), !Task.isCancelled else {
                if !currentAIConsentAllowed { modelWork = nil }
                return
            }
            if let offer = entry.offer, offer.revision >= modelSnapshot?.revision ?? .min {
                ModelNameMemory.remember(offer, for: modelFaceKey)
                modelSnapshot = offer
            }
            if let dest = entry.destination, dest.revision >= modelDestination?.revision ?? .min {
                modelDestination = dest
            }
            modelWork = store.sharedWorkSelection(for: principal)
            modelDestinationReadState = entry.destinationState
            return
        }
        modelDestinationReadState = .loading
        if modelWork?.value == nil { modelWork = modelDestinations.makeWorkSelection?() }
        let localWork = modelWork
        let localReadAccount = modelDestinations.subscriptions?.read
        async let destResult = readModelDestinationDirect()
        async let workLoad: Void = readModelWorkDirect(localWork)
        async let accountLoad: Void = readModelAccountDirect(localReadAccount)
        let (result, _, _) = await (destResult, workLoad, accountLoad)
        guard currentAIConsentAllowed, modelDestinations.isCurrent(),
              modelFaceReadLifetime.isCurrentLoad(token), !Task.isCancelled else {
            if !currentAIConsentAllowed {
                modelWork?.retire()
                modelWork = nil
            }
            return
        }
        if case let .value(value)? = result, value.revision >= modelDestination?.revision ?? .min {
            modelDestination = value
        }
        if let result {
            modelDestinationReadState = result.state
        }
    }

    @MainActor private func readModelDestinationDirect() async -> AssistantModelDestinationLoadResult? {
        await modelDestinations?.read()
    }

    @MainActor private func readModelWorkDirect(_ target: PhoneModelPickerWorkSelection?) async {
        await target?.reload()
    }

    @MainActor private func readModelAccountDirect(_ reads: PhoneSubscriptionAccountReads?) async {
        if let reads { await modelAccount.reload(reads) }
    }

    @MainActor private func apply(_ value: AgentDefinitionSnapshot) {
        snapshot = value
        conflict = nil
        loadFailed = false
        let parsed = AssistantPersonaPolicy.parse(value.definition?.soul ?? "",
                                                  primary: identity.isPrimary)
        persona = parsed
        nameEdit = AssistantCardEdit(saved: value.assistant.displayName,
                                      requirement: .nonEmpty)
        whatEdit = AssistantCardEdit(saved: parsed.what)
        whoEdit = AssistantCardEdit(saved: parsed.who)
        instructionsEdit = AssistantCardEdit(saved: parsed.instructions)
    }

    /// The bot handle: the directory editor (AS-5), or the read-only line.
    /// Both draw their own 16 pt inset. The editor's untyped buttons stay
    /// borderless, as they were outside a list, so each keeps its own target.
    private var handleSection: some View {
        Section {
            Group {
                if let handles {
                    AssistantHandleEditor(design: design, assistantName: displayName, actions: handles,
                                          disabled: offline || !aiConsentAllowed)
                } else {
                    handleRow
                }
            }
            .buttonStyle(.borderless)
        }
        .listRowInsets(EdgeInsets())
        .listRowBackground(rowBackground)
    }

    // MARK: Retire (AS-4)

    private var retireCopy: AssistantRetireCopy { AssistantRetireCopy(design: design) }
    private static let retireRowID = "assistant.card.retire.row"

    /// Desktop's delete section: its own group after the rows, the one
    /// destructive line, and a confirmation that says it is final. Nothing
    /// changes on the phone until the platform confirms; a failure keeps the
    /// card as it was and says so.
    @ViewBuilder private var retireSection: some View {
        if rows.contains(.retire), retire != nil {
            Section {
                Button(role: .destructive) {
                    guard currentAIConsentAllowed else { return }
                    retireFailed = false
                    confirmsRetire = true
                } label: {
                    HStack(spacing: kit.space(.s2)) {
                        Text(copy.text(.deleteRow, [.text(displayName)]))
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: kit.space(.s2))
                        if retiring { ProgressView().controlSize(.small) }
                    }
                    .foregroundStyle(atum.color(.danger, scheme: scheme))
                    .contentShape(Rectangle())
                }
                .disabled(retiring || offline || !aiConsentAllowed)
                .accessibilityIdentifier("assistant.card.retire")
                .id(Self.retireRowID)
            } footer: {
                if retireFailed {
                    Text(retireCopy.text(.agentRetireFailed))
                        .foregroundStyle(atum.color(.danger, scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("assistant.card.retire.failed")
                }
            }
            .listRowBackground(rowBackground)
        }
    }

    private func retireNow() {
        guard currentAIConsentAllowed, let retire, !retiring else { return }
        retiring = true
        retireFailed = false
        Task { @MainActor in
            defer { retiring = false }
            guard currentAIConsentAllowed else { return }
            let result = await retire.retire()
            switch result {
            case .retired: onRetired?()
            case .failed: retireFailed = true
            }
        }
    }

    private func revert(_ field: Field) {
        // A held conflict's baseline is stale: discarding it shows the
        // other device's version.
        if let personaField = field.persona, saveBand.isHeld(field), let persona {
            saveBand.discard(field)
            setEdit(personaField) { $0.accept(AssistantPersonaMerge.value(persona, personaField)) }
            return
        }
        saveBand.discard(field)
        if field == .name { nameRefusal = nil }
        switch field {
        case .name: nameEdit.revert()
        case .what: whatEdit.revert()
        case .who: whoEdit.revert()
        case .instructions: instructionsEdit.revert()
        }
    }

    /// The band's Retry. A held conflict is an explicit choice to write the
    /// newer draft over the other device's version, so it rebases first.
    private func retry() {
        guard currentAIConsentAllowed, let field = saveBand.retryField else { return }
        if let personaField = field.persona, saveBand.isHeld(field), let persona {
            setEdit(personaField) { $0.rebase(AssistantPersonaMerge.value(persona, personaField)) }
        }
        saveBand.begin(field)
        enqueue(field)
    }

    private func setEdit(_ field: AssistantPersonaField, _ change: (inout AssistantCardEdit) -> Void) {
        switch field {
        case .what: change(&whatEdit)
        case .who: change(&whoEdit)
        case .instructions: change(&instructionsEdit)
        }
    }

    private func enqueue(_ field: Field) {
        guard currentAIConsentAllowed else { return }
        if !queued.contains(field) { queued.append(field) }
        guard !writing else { return }
        writing = true
        Task { @MainActor in
            while !queued.isEmpty {
                guard currentAIConsentAllowed else {
                    queued.removeAll()
                    break
                }
                let next = queued.removeFirst()
                await save(next)
            }
            writing = false
        }
    }

    private func enqueueAllDirty() {
        guard currentAIConsentAllowed else { return }
        if nameEdit.isDirty { enqueue(.name) }
        if whatEdit.isDirty { enqueue(.what) }
        if whoEdit.isDirty { enqueue(.who) }
        if instructionsEdit.isDirty { enqueue(.instructions) }
    }

    @MainActor private func save(_ field: Field) async {
        guard currentAIConsentAllowed else {
            queued.removeAll()
            saveBand.discard(field)
            return
        }
        guard let base = conflict ?? snapshot else { return }
        if field == .name {
            await saveName(base)
        } else {
            await savePersona(field, base: base)
        }
    }

    @MainActor private func saveName(_ base: AgentDefinitionSnapshot) async {
        guard let rename = definition?.rename else {
            if nameEdit.isDirty { nameEdit.revert() }
            saveBand.discard(.name)
            return
        }
        guard let value = nameEdit.pendingSave() else {
            if nameEdit.isDirty { nameEdit.revert() }
            saveBand.discard(.name)
            return
        }
        saveBand.begin(.name)
        nameRefusal = nil
        guard value.unicodeScalars.count <= 40 else {
            nameRefusal = copy.text(.problemsTooLong)
            saveBand.settled(.name, note: nil)
            return
        }
        guard currentAIConsentAllowed else {
            saveBand.discard(.name)
            return
        }
        let result = await rename(base, value)
        switch result {
        case let .renamed(value):
            conflict = nil
            snapshot = value
            nameEdit.accept(value.assistant.displayName)
            saveBand.settled(.name, note: .saved)
        case let .refused(reason):
            nameRefusal = refusal(reason, name: value)
            saveBand.settled(.name, note: nil)
        case let .conflict(latest):
            conflict = latest
            if let latest, let soul = latest.definition?.soul {
                persona = AssistantPersonaPolicy.parse(soul, primary: identity.isPrimary)
            }
            saveBand.failed(.name, note: .changedElsewhere)
        case .failed:
            saveBand.failed(.name, note: .failed)
        }
    }

    /// Desktop PR #95: a persona edit is a field delta (`before` → `after`)
    /// rendered against the latest confirmed definition when it is sent, so
    /// a write never restores stale text in the other field. A revision
    /// conflict confirms the newer definition and tries once more; a change
    /// elsewhere to this same field shows the latest version instead.
    @MainActor private func savePersona(_ field: Field, base: AgentDefinitionSnapshot) async {
        guard let definition, let personaField = field.persona else { return }
        // A newer draft held over another device's change waits for Retry.
        if saveBand.isHeld(field) { return }
        let edit = self.edit(personaField)
        guard let after = edit.pendingSave() else {
            // Nothing left to write here (resolved or discarded).
            saveBand.discard(field)
            return
        }
        let before = edit.saved
        saveBand.begin(field)
        var base = base
        var conflicts = 0
        while true {
            guard currentAIConsentAllowed else {
                saveBand.discard(field)
                return
            }
            guard var value = base.definition else { return }
            let outcome = AssistantPersonaMerge.prepare(
                field: personaField, before: before, after: after, soul: value.soul,
                name: base.assistant.displayName, primary: identity.isPrimary
            )
            switch outcome {
            case .unchanged:
                confirm(base, settling: personaField, submitted: after)
                saveBand.settled(field, note: nil)
                return
            case .elsewhere:
                if self.edit(personaField).hasNewerDraft(than: after) {
                    // Typed past what was sent: keep it (and its stale
                    // baseline), show the conflict, and write only on Retry.
                    confirm(base, settling: nil)
                    saveBand.failed(field, note: .personaConflict, held: true)
                } else {
                    confirm(base, settling: personaField)
                    saveBand.settled(field, note: .personaConflict)
                }
                return
            case .unsafe:
                // The persona is ambiguous, or the write would not read back
                // as intended: nothing is written and the draft stays.
                confirm(base, settling: nil)
                saveBand.failed(field, note: .failed)
                return
            case let .write(soul):
                // Desktop: after a second revision conflict the write is a failure.
                guard conflicts < 2 else {
                    saveBand.failed(field, note: .failed)
                    return
                }
                guard currentAIConsentAllowed else {
                    saveBand.discard(field)
                    return
                }
                value.soul = soul
                switch await definition.save(base, value) {
                case let .saved(saved):
                    confirm(saved, settling: personaField, submitted: after)
                    saveBand.settled(field, note: .saved)
                    return
                case let .conflict(latest?):
                    confirm(latest, settling: nil)
                    base = latest
                    conflicts += 1
                case .conflict(nil), .failed:
                    saveBand.failed(field, note: .failed)
                    return
                }
            }
        }
    }

    private func edit(_ field: AssistantPersonaField) -> AssistantCardEdit {
        switch field {
        case .what: whatEdit
        case .who: whoEdit
        case .instructions: instructionsEdit
        }
    }

    /// The definition the platform confirmed becomes the card's. `settling`
    /// takes the latest value even though it was being edited (it was just
    /// saved, or it changed elsewhere); every other field takes it only when
    /// the person has nothing pending there, so their other edits are kept.
    /// With `submitted` (the draft that save sent), the settled field's
    /// baseline advances even while it is focused, and a draft typed after
    /// that save started is kept for the next write.
    @MainActor private func confirm(_ value: AgentDefinitionSnapshot,
                                    settling settled: AssistantPersonaField?,
                                    submitted: String? = nil) {
        snapshot = value
        conflict = nil
        let parsed = AssistantPersonaPolicy.parse(value.definition?.soul ?? "",
                                                  primary: identity.isPrimary)
        persona = parsed
        for field in AssistantPersonaField.allCases {
            let latest = AssistantPersonaMerge.value(parsed, field)
            let current = edit(field)
            if field == settled, let submitted {
                setEdit(field) { $0.settle(latest, submitted: submitted) }
                continue
            }
            let settles = field == settled
                || (settled.map { AssistantPersonaMerge.visibleField(parsed, $0) } == field)
            guard settles || !current.isDirty, focused != Field(field), editorFocus != Field(field) else { continue }
            switch field {
            case .what: whatEdit.accept(latest)
            case .who: whoEdit.accept(latest)
            case .instructions: instructionsEdit.accept(latest)
            }
        }
    }

    private func refusal(_ reason: AssistantNameRefusal, name: String) -> String {
        switch reason {
        case .reserved: return copy.text(.primaryTip)
        case .taken: return copy.text(.problemsDuplicate, [.text(name)])
        case .invalid: return copy.text(.saveFailed)
        }
    }

    // MARK: Photo and routines

    private func loadPhoto(_ item: PhotosPickerItem) {
        guard currentAIConsentAllowed, let avatar else {
            photoItem = nil
            return
        }
        Task { @MainActor in
            guard currentAIConsentAllowed else {
                photoItem = nil
                return
            }
            photoFailed = false
            photoSaved = false
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let prepared = try? AssistantAvatarPhoto.prepare(data) else {
                photoItem = nil
                photoFailed = true
                return
            }
            guard currentAIConsentAllowed else {
                photoItem = nil
                return
            }
            let result = await avatar.save(prepared)
            photoItem = nil
            switch result {
            case .saved: photoSaved = true
            case .failed: photoFailed = true
            }
        }
    }

    @MainActor private func savePhoto(_ image: AgentAvatarImage?) async {
        guard currentAIConsentAllowed, let avatar else { return }
        savingPhoto = true
        photoFailed = false
        photoSaved = false
        let result = await avatar.save(image)
        savingPhoto = false
        switch result {
        case .saved: photoSaved = true
        case .failed: photoFailed = true
        }
    }

    private func startRoutineProbe(using routines: AssistantRoutineActions) {
        guard !routineProbed else { return }
        routineProbed = true
        let probe = routineProbe ?? AgentRoutinesProbe(read: routines.read)
        routineProbe = probe
        guard routineTask == nil else { return }
        routineTaskGeneration &+= 1
        let generation = routineTaskGeneration
        routineTask = Task { @MainActor in
            defer {
                if routineTaskGeneration == generation { routineTask = nil }
            }
            guard let phase = await probe.probe(), !Task.isCancelled else { return }
            routinePhase = phase
        }
    }

    private var routineStatus: String? {
        switch routinePhase {
        case .preparing: return copy.text(.setupRowWorking)
        case .legacyPending: return nil
        case .failed: return copy.text(.retry)
        case .ready:
            guard let count = routineProbe?.routineCount else { return nil }
            return copy.routineCount(count)
        case .idle, .loading: return nil
        }
    }
}

/// The card's words from the pinned desktop export. Keys stay in one place so
/// the coordinator can see exactly what the phone reads.
enum AssistantCardCopyKey: String {
    case menuEdit = "src.matrix.assistant-card.copy.assistantCardCopies.menuEdit"
    case deleteRow = "src.matrix.assistant-card.copy.assistantCardCopies.deleteRow"
    case sheetLabel = "src.matrix.assistant-card.copy.assistantCardCopies.sheetLabel"
    case done = "src.matrix.assistant-card.copy.assistantCardCopies.done"
    case message = "src.matrix.assistant-card.copy.assistantCardCopies.message"
    case privacy = "src.matrix.assistant-card.copy.assistantCardCopies.privacy"
    case avatarBand = "src.matrix.assistant-card.copy.assistantCardCopies.avatarBand"
    case avatarLabel = "src.matrix.assistant-card.copy.assistantCardCopies.avatarLabel"
    case photoRemove = "src.matrix.assistant-card.copy.assistantCardCopies.photoRemove"
    case photoError = "src.matrix.assistant-card.copy.assistantCardCopies.photoError"
    case photoSaving = "src.matrix.roster-create-copy.copies.photoSaving"
    case nameLabel = "src.matrix.assistant-card.copy.assistantCardCopies.nameLabel"
    case nameField = "src.matrix.assistant-card.copy.assistantCardCopies.nameField"
    case nameHelper = "src.matrix.assistant-card.copy.assistantCardCopies.nameHelper"
    case nameLeft = "src.matrix.assistant-card.copy.assistantCardCopies.nameLeft"
    case primaryTip = "src.matrix.assistant-card.copy.assistantCardCopies.primaryTip"
    case renamed = "src.matrix.assistant-card.copy.assistantCardCopies.renamed"
    case undo = "src.matrix.assistant-card.copy.assistantCardCopies.undo"
    case undone = "src.matrix.assistant-card.copy.assistantCardCopies.undone"
    case saved = "src.matrix.assistant-card.copy.assistantCardCopies.saved"
    case saving = "src.matrix.assistant-card.copy.assistantCardCopies.saving"
    case saveFailed = "src.matrix.assistant-card.copy.assistantCardCopies.saveFailed"
    case retry = "src.matrix.assistant-card.copy.assistantCardCopies.retry"
    case changedElsewhere = "src.matrix.assistant-card.copy.assistantCardCopies.changedElsewhere"
    case offline = "src.matrix.assistant-card.copy.assistantCardCopies.offline"
    case loadFailed = "src.matrix.assistant-card.copy.assistantCardCopies.loadFailed"
    case purposeLabel = "src.matrix.assistant-card.copy.assistantCardCopies.purposeLabel"
    case purposePlaceholder = "src.matrix.assistant-card.copy.assistantCardCopies.purposePlaceholder"
    case personality = "src.matrix.assistant-card.copy.assistantCardCopies.personality"
    case personalityEmpty = "src.matrix.assistant-card.copy.assistantCardCopies.personalityEmpty"
    case personalityPlaceholder = "src.matrix.assistant-card.copy.assistantCardCopies.personalityPlaceholder"
    case instructions = "src.matrix.assistant-card.copy.assistantCardCopies.instructions"
    case footnote = "src.matrix.assistant-card.copy.assistantCardCopies.footnote"
    /// Desktop's About section and editor (agent card revamp 2026-11-28).
    case sectionAbout = "src.matrix.assistant-card.copy.assistantCardCopies.sectionAbout"
    case aboutEdit = "src.matrix.assistant-card.copy.assistantCardCopies.aboutEdit"
    case aboutEmpty = "src.matrix.assistant-card.copy.assistantCardCopies.aboutEmpty"
    case editorTitle = "src.matrix.assistant-card.copy.assistantCardCopies.editorTitle"
    case editorWhat = "src.matrix.assistant-card.copy.assistantCardCopies.editorWhat"
    /// Desktop PR #95's quiet length hint and per-field conflict line.
    case longPersona = "src.matrix.assistant-card.copy.assistantCardCopies.longPersona"
    case personaConflict = "src.matrix.assistant-card.copy.assistantCardCopies.personaConflict"
    case pet = "src.matrix.assistant-card.copy.assistantCardCopies.pet"
    case petChoose = "src.matrix.assistant-card.copy.assistantCardCopies.petChoose"
    case skills = "src.matrix.assistant-card.copy.assistantCardCopies.skills"
    case skillsLabel = "src.matrix.assistant-card.copy.assistantCardCopies.skillsLabel"
    case skillsLabelZero = "src.matrix.assistant-card.copy.assistantCardCopies.skillsLabel.count=0"
    case skillsLabelOne = "src.matrix.assistant-card.copy.assistantCardCopies.skillsLabel.count=1"
    case findSkills = "src.matrix.assistant-card.copy.assistantCardCopies.findSkills"
    case routines = "src.matrix.assistant-card.copy.assistantCardCopies.routines"
    /// Kept behind a pin presence check for older design exports.
    case routineCount = "src.matrix.assistant-card.copy.assistantCardCopies.routineCount"
    case addRoutine = "src.matrix.assistant-card.copy.assistantCardCopies.addRoutine"
    case routineEmpty = "src.matrix.assistant-card.copy.assistantCardCopies.routineEmpty"
    case routineLegacyPending = "src.matrix.assistant-card.copy.assistantCardCopies.routineLegacyPending"
    case routineTitle = "src.matrix.assistant-card.copy.assistantCardCopies.routineTitle"
    case routineInstruction = "src.matrix.assistant-card.copy.assistantCardCopies.routineInstruction"
    case routineSchedule = "src.matrix.assistant-card.copy.assistantCardCopies.routineSchedule"
    case routineOnce = "src.matrix.assistant-card.copy.assistantCardCopies.routineOnce"
    case routineDaily = "src.matrix.assistant-card.copy.assistantCardCopies.routineDaily"
    case routineWeekly = "src.matrix.assistant-card.copy.assistantCardCopies.routineWeekly"
    case routineMonthly = "src.matrix.assistant-card.copy.assistantCardCopies.routineMonthly"
    case routineDate = "src.matrix.assistant-card.copy.assistantCardCopies.routineDate"
    case routineTime = "src.matrix.assistant-card.copy.assistantCardCopies.routineTime"
    case routineWeekdays = "src.matrix.assistant-card.copy.assistantCardCopies.routineWeekdays"
    case routineMonthDay = "src.matrix.assistant-card.copy.assistantCardCopies.routineMonthDay"
    case routineTimezone = "src.matrix.assistant-card.copy.assistantCardCopies.routineTimezone"
    case routineNotifications = "src.matrix.assistant-card.copy.assistantCardCopies.routineNotifications"
    case routineEnabled = "src.matrix.assistant-card.copy.assistantCardCopies.routineEnabled"
    case routinePause = "src.matrix.assistant-card.copy.assistantCardCopies.routinePause"
    case routineResume = "src.matrix.assistant-card.copy.assistantCardCopies.routineResume"
    case routineRunNow = "src.matrix.assistant-card.copy.assistantCardCopies.routineRunNow"
    case routineHistory = "src.matrix.assistant-card.copy.assistantCardCopies.routineHistory"
    case routineNext = "src.matrix.assistant-card.copy.assistantCardCopies.routineNext"
    case routinePaused = "src.matrix.assistant-card.copy.assistantCardCopies.routinePaused"
    case routineDelete = "src.matrix.assistant-card.copy.assistantCardCopies.routineDelete"
    case routineDeleteBody = "src.matrix.assistant-card.copy.assistantCardCopies.routineDeleteBody"
    case routineConflict = "src.matrix.assistant-card.copy.assistantCardCopies.routineConflict"
    case routineRunsEmpty = "src.matrix.assistant-card.copy.assistantCardCopies.routineRunsEmpty"
    case routineCompleted = "src.matrix.assistant-card.copy.assistantCardCopies.routineCompleted"
    case routineStopped = "src.matrix.assistant-card.copy.assistantCardCopies.routineStopped"
    case routineSkipped = "src.matrix.assistant-card.copy.assistantCardCopies.routineSkipped"
    case routineFailed = "src.matrix.assistant-card.copy.assistantCardCopies.routineFailed"
    case routineWaiting = "src.matrix.assistant-card.copy.assistantCardCopies.routineWaiting"
    case problemsDuplicate = "src.matrix.assistant-card.copy.assistantCardCopies.problems.duplicate"
    case problemsTooLong = "src.matrix.assistant-card.copy.assistantCardCopies.problems.tooLong"
    case setupRow = "src.matrix.assistant-card.copy.assistantCardCopies.setupRow"
    case setupRowNotReady = "src.matrix.assistant-card.copy.assistantCardCopies.setupRowNotReady"
    case setupRowWorking = "src.matrix.assistant-card.copy.assistantCardCopies.setupRowWorking"
}

@MainActor
struct AssistantCardCopy {
    let design: LiveDesign

    func text(_ key: AssistantCardCopyKey,
              _ arguments: [AtumCopy.Argument] = []) -> String {
        design.text(key.rawValue, arguments: arguments)
    }

    /// A routine word the pin may not carry yet: the pin first, then
    /// desktop's own value in the app language (`AssistantRoutinePendingCopy`).
    func routine(_ key: AssistantRoutinePendingCopy.Key, name: String? = nil) -> String {
        if design.copy.contains(key.exportKey) {
            return design.text(key.exportKey, words: name.map { [$0] } ?? [])
        }
        return AssistantRoutinePendingCopy.text(key, locale: design.locale, name: name)
    }

    /// An AS-6 routine word: the pin first, then desktop's own value in the
    /// app language (`AssistantRoutinePolishCopy`).
    func polish(_ key: AssistantRoutinePolishCopy.Key, _ arguments: [String] = []) -> String {
        if design.copy.contains(key.exportKey) {
            return design.text(key.exportKey, words: arguments)
        }
        return AssistantRoutinePolishCopy.text(key, locale: design.locale, arguments: arguments)
    }

    /// Desktop `matrixRoutineScheduleWords`: "Every day at 8:00".
    func scheduleWords(_ routine: AgentRoutine) -> String {
        AssistantRoutineWords.schedule(Self.shape(routine.schedule), timezone: routine.timezone,
                                       locale: design.locale, resolve: { polish($0, $1) })
    }

    /// Desktop `matrixRoutineNextWords`, or nil for "Paused".
    func nextWords(_ routine: AgentRoutine, now: Date = Date()) -> String? {
        AssistantRoutineWords.next(
            at: routine.nextRunAt.map { Date(timeIntervalSince1970: Double($0) / 1_000) },
            enabled: routine.enabled, timezone: routine.timezone, deviceTimeZone: .current,
            now: now, locale: design.locale, resolve: { polish($0, $1) })
    }

    static func shape(_ schedule: AgentRoutineSchedule) -> AssistantRoutineScheduleShape {
        switch schedule {
        case let .once(runAt): .once(runAt)
        case let .daily(hour, minute): .daily(hour: hour, minute: minute)
        case let .weekly(hour, minute, weekdays): .weekly(hour: hour, minute: minute, weekdays: weekdays)
        case let .monthly(day, hour, minute): .monthly(day: day, hour: hour, minute: minute)
        case .unsupported: .other
        }
    }

    /// The value beside "Routines": "3 routines", "None yet", "Chưa có".
    func routineCount(_ count: Int) -> String {
        let key = AssistantCardCopyKey.routineCount.rawValue
        if design.copy.contains(key) { return design.text(key, arguments: [.number(Int64(max(0, count)))]) }
        return AssistantRoutinePendingCopy.count(count, locale: design.locale)
    }
}

enum AssistantRetireResult: Equatable { case retired, failed }

/// Retiring one non-primary assistant (AS-4): the platform's one call, then
/// the host takes its chat off the list.
struct AssistantRetireActions {
    let retire: @MainActor () async -> AssistantRetireResult
}

/// Desktop's delete and name-refusal words: the pin first, then desktop's
/// own `t.matrixShell` values in the app language (`AssistantShellPendingCopy`).
@MainActor
struct AssistantRetireCopy {
    let design: LiveDesign

    func text(_ key: AssistantShellPendingCopy.Key, name: String? = nil) -> String {
        if design.copy.contains(key.exportKey) {
            return design.text(key.exportKey, words: name.map { [$0] } ?? [])
        }
        return AssistantShellPendingCopy.text(key, locale: design.locale, name: name)
    }
}

/// The few card words that live outside the assistant-card export group, plus
/// the one home place word (`cloudPlace`) the mobile pin does not carry yet.
/// It is derived from the existing cloud word, so no new translation is
/// invented; promoting the desktop key is a follow-up.
@MainActor
enum AssistantCardStandaloneCopy {
    static func botName(_ design: LiveDesign) -> String {
        design.text("shared.matrix-alias-copy.copy.botName")
    }

    static func botNone(_ design: LiveDesign) -> String {
        design.text("shared.matrix-alias-copy.copy.botNone")
    }

    static func model(_ design: LiveDesign) -> String {
        design.text("desktop.atum.settings.model")
    }
}
