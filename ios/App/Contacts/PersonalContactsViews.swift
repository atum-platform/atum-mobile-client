import AtumChat
import AtumNativeAPI
import SwiftUI

// REQ-CONTACT-MANAGEMENT-01 Slice 2: Personal Contacts on the phone.
//
// Personal mode only. A contact is the owner's private note about one Atum
// person: their own name for them, the relationship in their own words and a
// private note. Nothing here reads Team Space roles, company membership,
// guest or audience eligibility, or the device address book (M2's system
// picker hands back only the one email the person chooses, out of process:
// `SingleContactPicker`), and saving a contact never creates a chat (Message
// does, through `openPerson`).
//
// Every record is keyed by `contactId` / the subject's Matrix ID; names,
// photos and @handles are display decoration fetched beside it.

// MARK: - Actions and copy

/// What the Contacts surfaces may do. Built by the shell only while
/// `LiveAppModel.personalContactsEntryVisible` is true.
struct PersonalContactsActions {
    let store: PersonalContactsStore
    /// Find people by name, @handle or exact email (`HomePeopleSearch`).
    let search: (String) async -> [HomeGroupCandidate]?
    /// A saved person's profile (name, photo, verified handle).
    let profile: (String) async -> HomeGroupCandidate?
    /// Opens (or starts) the one-to-one chat (`openPerson`). Nil hides Message.
    var message: ((String) async -> HomeAddFriendResult)?
    /// Shows an opened chat once the sheets have closed.
    var openRoom: ((String) -> Void)?
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?
    var handles: PersonHandleLookup?
    /// The account scope these actions were built in
    /// (`LiveAppModel.accountScopeGeneration`). A change closes every sheet.
    let accountGeneration: UInt64
    /// Still that account scope: checked before every store call and after
    /// every `await`, so nothing runs against a rebound account.
    let isCurrent: @MainActor () -> Bool
    /// W4 M3b: the owner's primary assistant, for Block / Unblock from the
    /// assistant on a saved person's card. Nil hides it (no reach route, no
    /// active primary assistant, Team Space).
    var assistantReach: AssistantReachabilityContext? = nil
    /// REQ-A-TALKS-TO-B-BOT-INITIATOR-01: starts (or reuses) a chat with a
    /// saved contact's assistant and waits until it is joined here
    /// (`LiveAppModel.startContactAssistantChat`). The second argument runs
    /// once the server answered. Nil hides "Message assistant".
    var messageAssistant: ((String, @escaping @MainActor () -> Void) async -> PublicAgentStartResult)? = nil
    /// The signed-in account: a person's own card never offers their assistant.
    var ownUserID: String? = nil
}

/// A one-to-one Personal chat's "Personal contact" (`ChatInfoActions`).
struct PersonalContactInfoActions {
    /// The other person's Matrix ID (`LiveAppModel.personalContactPeer`).
    let peerUserID: String
    let contacts: PersonalContactsActions
}

/// Pinned `AtumDesign` copy for Personal Contacts (`atum-desktop@44097055`).
@MainActor
enum PersonalContactsCopy {
    static func text(_ key: PersonalContactsCopyKey, design: LiveDesign) -> String {
        design.text(key.exportKey)
    }

    static func count(_ count: Int, design: LiveDesign) -> String {
        if count == 1 { return design.text(PersonalContactsCopyKey.countOne.exportKey) }
        return design.text(PersonalContactsCopyKey.count.exportKey, arguments: [.number(Int64(count))])
    }

    /// Message's failure reuses Start chat's existing words.
    static func startFailed(design: LiveDesign) -> String {
        design.text("src.matrix.roster-create-copy.copies.startFailed")
    }

    static func searchFailed(design: LiveDesign) -> String {
        design.text("src.matrix.roster-create-copy.copies.searchFailed")
    }
}

/// "Message assistant" words: the pinned export when present, else Neon's
/// locked five-locale table (`ContactAssistantInitiatorCopy`).
@MainActor
enum ContactAssistantInitiatorText {
    typealias Key = ContactAssistantInitiatorCopy.Key

    // PENDING-COPY:src.matrix.contact-assistant-initiator-copy.copies.*
    static func text(_ design: LiveDesign, _ key: Key,
                     arguments: [ContactAssistantInitiatorCopy.Argument] = []) -> String {
        ContactAssistantInitiatorCopy.text(key, locale: design.locale, arguments: arguments) { exportKey, arguments in
            guard design.copy.contains(exportKey) else { return nil }
            return try? design.copy.text(exportKey, locale: design.locale,
                                         arguments: arguments.map(AssistantReachText.atumArgument))
        }
    }
}

/// Profiles for the people the list shows, read once per person per sheet.
@MainActor
@Observable
final class PersonalContactProfiles {
    private(set) var byUser = [String: HomeGroupCandidate]()
    @ObservationIgnored private var asked = Set<String>()

    func load(_ userID: String, using profile: (String) async -> HomeGroupCandidate?) async {
        guard !asked.contains(userID) else { return }
        asked.insert(userID)
        if let person = await profile(userID) { byUser[userID] = person }
    }
}

/// One card to show: a saved contact (by subject) or a person found by Add.
struct PersonalContactCardRequest: Identifiable, Equatable {
    /// The subject's Matrix ID: one card per person.
    let subject: String
    var profile: HomeGroupCandidate?
    /// Picked from Add contact's search: a saved person says so.
    var fromSearch = false
    var id: String { subject }
}

// MARK: - The Contacts list

/// Home's Contacts sheet: search, the saved people, Add contact, and every
/// loading, empty, failed and stale state the store can be in.
struct PersonalContactsListView: View {
    let design: LiveDesign
    let actions: PersonalContactsActions
    let close: () -> Void

    @ObservedObject private var store: PersonalContactsStore
    @State private var query = ""
    @State private var path = [Route]()
    @State private var card: PersonalContactCardRequest?
    @State private var profiles = PersonalContactProfiles()
    @Environment(\.colorScheme) private var scheme

    private enum Route: Hashable { case add }

    init(design: LiveDesign, actions: PersonalContactsActions, close: @escaping () -> Void) {
        self.design = design
        self.actions = actions
        self.close = close
        _store = ObservedObject(wrappedValue: actions.store)
    }

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var locale: Locale { Locale(identifier: design.locale) }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if showsStaleBanner { staleSection }
                if phase == .list {
                    Section {
                        ForEach(matches) { entry in row(entry) }
                    } header: {
                        Text(verbatim: PersonalContactsCopy.count(entries.count, design: design))
                            .accessibilityIdentifier("contacts.count")
                    } footer: {
                        Text(verbatim: copy(.privateHint))
                    }
                    .listRowBackground(atum.color(.cell, scheme: scheme))
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(atum.color(.ground, scheme: scheme))
            .overlay { stateOverlay }
            .scrollDismissesKeyboard(.immediately)
            .refreshable {
                guard actions.isCurrent() else { return }
                await store.refresh()
            }
            .phoneScreenName(copy(.title))
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: Text(verbatim: copy(.searchPlaceholder)))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { close() }
                        .accessibilityLabel(copy(.cancelAction))
                }
                ToolbarItem(placement: .primaryAction) {
                    NavigationLink(value: Route.add) {
                        Image(atum.symbol(.plus))
                    }
                    .accessibilityLabel(copy(.addAction))
                    .accessibilityIdentifier("contacts.add")
                }
            }
            .navigationDestination(for: Route.self) { _ in
                PersonalContactAddView(design: design, actions: actions) { request in
                    card = request
                }
            }
        }
        .atumDesign(visual: atum)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("contacts.list")
        .atumSheet(item: $card) { request in
            PersonalContactDetailSheet(design: design, request: request, actions: actions,
                                       showsMessage: true) { outcome in
                guard card?.subject == request.subject else { return }
                card = nil
                switch outcome {
                case .saved, .removed: path = []
                case let .messaged(roomID):
                    close()
                    if actions.isCurrent() { actions.openRoom?(roomID) }
                case .closed, .unavailable: break
                }
            }
        }
        // Contacts switched off, or the account changed, while open: leave quietly.
        .onChange(of: store.state) { _, state in
            if state == .unavailable { close() }
        }
        .onChange(of: actions.accountGeneration) { _, _ in close() }
        .task {
            guard actions.isCurrent() else { return close() }
            if store.state == .idle || store.isStale { await store.refresh() }
        }
    }

    // MARK: Projection

    private var entries: [PersonalContactsListEntry] {
        store.contacts.map { contact in
            let subject = contact.subject.matrixUser.rawValue
            let person = profiles.byUser[subject]
            return PersonalContactsListEntry(
                id: contact.contactId.rawValue, subject: subject, alias: contact.alias,
                relationship: contact.relationship, note: contact.note, displayName: person?.name,
                handle: person?.handle ?? actions.handles?.handle(subject),
                isSubjectUnavailable: contact.subject.state == .unavailable,
                unnamed: PeopleNameWords.unnamed)
        }
    }

    private var matches: [PersonalContactsListEntry] {
        PersonalContactsFilter.sorted(PersonalContactsFilter.filter(entries, query: query, locale: locale),
                                      locale: locale)
    }

    private var phase: PersonalContactsListPhase {
        PersonalContactsListProjection.phase(status: PersonalContactsEditing.status(store.state),
                                             contactCount: store.contacts.count,
                                             matchCount: matches.count, query: query)
    }

    private var showsStaleBanner: Bool {
        PersonalContactsListProjection.showsStaleBanner(phase: phase, isStale: store.isStale)
    }

    // MARK: Pieces

    private func row(_ entry: PersonalContactsListEntry) -> some View {
        Button {
            card = PersonalContactCardRequest(subject: entry.subject, profile: profiles.byUser[entry.subject])
        } label: {
            PersonalContactRowView(design: design, entry: entry,
                                   avatarURL: profiles.byUser[entry.subject]?.avatarURL,
                                   load: actions.loadMatrixThumbnail)
        }
        .buttonStyle(.plain)
        .accessibilityHint(Text(verbatim: copy(.openCardAction)))
        .accessibilityIdentifier("contacts.row.\(entry.id)")
        .requestingHandles([entry.subject], from: actions.handles)
        .task(id: entry.subject) {
            guard actions.isCurrent() else { return }
            await profiles.load(entry.subject, using: actions.profile)
        }
    }

    private var staleSection: some View {
        Section {
            VStack(alignment: .leading, spacing: atum.kit.space(.s2)) {
                Label {
                    Text(verbatim: copy(.staleBanner))
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                } icon: {
                    Image(atum.symbol(.alertCircle))
                        .foregroundStyle(atum.kitColor(.warn, scheme: scheme))
                }
                Button(copy(.refreshAction)) {
                    Task { @MainActor in
                        guard actions.isCurrent() else { return close() }
                        await store.refresh()
                    }
                }
                    .accessibilityIdentifier("contacts.stale.refresh")
            }
            .frame(minHeight: 44, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("contacts.stale")
        }
        .listRowBackground(atum.kitColor(.warnFill, scheme: scheme))
    }

    @ViewBuilder private var stateOverlay: some View {
        switch phase {
        case .loading:
            ContentUnavailableView {
                ProgressView()
            } description: {
                Text(verbatim: copy(.loading))
            }
            .accessibilityIdentifier("contacts.loading")
        case .failed:
            ContentUnavailableView {
                Text(verbatim: copy(.loadFailedTitle))
            } description: {
                Text(verbatim: copy(.loadFailedBody))
            } actions: {
                Button(copy(.retryAction)) {
                    Task { @MainActor in
                        guard actions.isCurrent() else { return close() }
                        await store.refresh()
                    }
                }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("contacts.retry")
            }
            .accessibilityIdentifier("contacts.failed")
        case .empty:
            ContentUnavailableView {
                Label {
                    Text(verbatim: copy(.emptyTitle))
                } icon: {
                    Image(atum.symbol(.user))
                }
            } description: {
                Text(verbatim: copy(.emptyBody))
            } actions: {
                NavigationLink(value: Route.add) {
                    Text(verbatim: copy(.addAction))
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("contacts.empty.add")
            }
            .accessibilityIdentifier("contacts.empty")
        case .searchEmpty:
            ContentUnavailableView {
                Text(verbatim: copy(.searchEmptyTitle))
            } description: {
                Text(verbatim: copy(.searchEmptyBody))
            }
            .accessibilityIdentifier("contacts.searchEmpty")
        case .list, .hidden:
            EmptyView()
        }
    }

    private func copy(_ key: PersonalContactsCopyKey) -> String {
        PersonalContactsCopy.text(key, design: design)
    }
}

/// One saved person: face, your name for them (or theirs), their verified
/// @handle, the relationship capsule and "Account unavailable" when it applies.
struct PersonalContactRowView: View {
    let design: LiveDesign
    let entry: PersonalContactsListEntry
    let avatarURL: String?
    let load: ((String, Int) async -> Data?)?
    var avatarSize: CGFloat = 44

    @State private var art: AtumAvatarArt?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        HStack(alignment: .top, spacing: atum.kit.space(.s3)) {
            AtumAvatar(kind: .person, name: entry.primaryName, art: art, size: avatarSize)
            VStack(alignment: .leading, spacing: atum.kit.space(.s1)) {
                Text(verbatim: entry.primaryName)
                    .font(.body)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .lineLimit(lineLimit)
                if let line = secondLine {
                    Text(verbatim: line)
                        .font(.caption)
                        .foregroundStyle(atum.color(.muted, scheme: scheme))
                        .lineLimit(lineLimit)
                }
                if entry.relationship != nil || entry.isSubjectUnavailable {
                    // Capsules wrap under the name at every text size.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: atum.kit.space(.s2)) { capsules }
                        VStack(alignment: .leading, spacing: atum.kit.space(.s1)) { capsules }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spoken))
        .task(id: avatarURL) {
            art = nil
            guard let uri = avatarURL, let load,
                  let bytes = await load(uri, AtumAvatar.thumbnailPixelSide(for: avatarSize)),
                  !Task.isCancelled else { return }
            art = await AtumAvatarArt.load(data: bytes, pixelSide: AtumAvatar.thumbnailPixelSide(for: avatarSize))
        }
    }

    @ViewBuilder private var capsules: some View {
        if let relationship = entry.relationship {
            PersonalContactCapsule(design: design, text: relationship, tone: .quiet)
        }
        if entry.isSubjectUnavailable {
            PersonalContactCapsule(design: design, text: PersonalContactsCopy.text(.subjectUnavailableBadge, design: design),
                                   tone: .warning)
                .accessibilityIdentifier("contacts.row.unavailable")
        }
    }

    private var lineLimit: Int { dynamicTypeSize.isAccessibilitySize ? 4 : 1 }

    /// The verified @handle (never one that repeats the name), else the
    /// profile name under your own alias.
    private var secondLine: String? {
        PersonHandleText.line(entry.handle, name: entry.primaryName) ?? entry.secondaryName
    }

    private var spoken: String {
        [entry.primaryName, secondLine, entry.relationship,
         entry.isSubjectUnavailable ? PersonalContactsCopy.text(.subjectUnavailableBadge, design: design) : nil]
            .compactMap { $0 }.joined(separator: ", ")
    }
}

/// A small rounded label: a relationship, or a state.
struct PersonalContactCapsule: View {
    enum Tone { case quiet, warning }
    let design: LiveDesign
    let text: String
    let tone: Tone
    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        Text(verbatim: text)
            .font(.caption)
            .foregroundStyle(tone == .warning ? atum.kitColor(.warn, scheme: scheme) : atum.kitColor(.ink2, scheme: scheme))
            .lineLimit(2)
            .padding(.horizontal, atum.kit.space(.s2))
            .padding(.vertical, atum.kit.space(.s1))
            .background(tone == .warning ? atum.kitColor(.warnFill, scheme: scheme) : atum.kitColor(.fillQuiet, scheme: scheme),
                        in: Capsule())
    }
}

// MARK: - Add contact

/// Add contact: the existing people search (name, @handle, exact email).
/// Picking someone opens their card to save; it never opens a chat.
struct PersonalContactAddView: View {
    let design: LiveDesign
    let actions: PersonalContactsActions
    let pick: (PersonalContactCardRequest) -> Void

    @ObservedObject private var store: PersonalContactsStore
    @State private var query = ""
    @State private var matches = [HomeGroupCandidate]()
    @State private var searching = false
    @State private var failed = false
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    init(design: LiveDesign, actions: PersonalContactsActions,
         pick: @escaping (PersonalContactCardRequest) -> Void) {
        self.design = design
        self.actions = actions
        self.pick = pick
        _store = ObservedObject(wrappedValue: actions.store)
    }

    var body: some View {
        Form {
            Section {
                Text(verbatim: copy(.findPersonHint))
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                TextField(copy(.findPersonPlaceholder), text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.emailAddress)
                    .submitLabel(.search)
                    .focused($focused)
                    .accessibilityIdentifier("contacts.add.query")
            }
            .listRowBackground(atum.color(.cell, scheme: scheme))
            // M2 (OD-4): one person from the device's contacts, exact lookup only.
            SingleContactPickerSection(design: design, actions: actions, open: pick)
            if searching {
                Section { ProgressView().frame(maxWidth: .infinity) }
                    .listRowBackground(Color.clear)
            }
            if !matches.isEmpty {
                Section {
                    ForEach(matches) { person in
                        Button {
                            pick(PersonalContactCardRequest(subject: person.id, profile: person, fromSearch: true))
                        } label: {
                            HStack(spacing: atum.kit.space(.s2)) {
                                HomeDiscoveryPersonRow(design: design, person: person,
                                                       load: actions.loadMatrixThumbnail, handles: actions.handles)
                                Spacer(minLength: 0)
                                if store.contact(forSubject: person.id) != nil {
                                    PersonalContactCapsule(design: design, text: copy(.savedBadge), tone: .quiet)
                                        .accessibilityIdentifier("contacts.add.saved")
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("contacts.add.person")
                    }
                }
                .listRowBackground(atum.color(.cell, scheme: scheme))
            }
            if failed {
                Section {
                    Text(verbatim: PersonalContactsCopy.searchFailed(design: design))
                        .foregroundStyle(atum.color(.danger, scheme: scheme))
                }
                .listRowBackground(atum.color(.cell, scheme: scheme))
            }
        }
        .scrollContentBackground(.hidden)
        .background(atum.color(.ground, scheme: scheme))
        .scrollDismissesKeyboard(.immediately)
        .phoneScreenName(copy(.findPersonTitle))
        .onAppear { focused = true }
        .task(id: query) {
            matches = []
            failed = false
            searching = false
            let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty else { return }
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            guard actions.isCurrent() else { return }
            searching = true
            let found = await actions.search(term)
            guard !Task.isCancelled, actions.isCurrent() else { return }
            searching = false
            matches = (found ?? []).filter { $0.kind == .person && PersonalContactsContract.isValidMatrixUser($0.id) }
            failed = found == nil
        }
    }

    private func copy(_ key: PersonalContactsCopyKey) -> String {
        PersonalContactsCopy.text(key, design: design)
    }
}

// MARK: - The contact card

/// One person's card, to save them (create) or to view, edit and remove a
/// saved contact. The same sheet serves Contacts, Add contact and a person
/// chat's info panel.
struct PersonalContactDetailSheet: View {
    enum Outcome: Equatable {
        case saved
        case removed
        case closed
        case messaged(String)
        /// Contacts switched off while the card was open.
        case unavailable
    }

    let design: LiveDesign
    let request: PersonalContactCardRequest
    let actions: PersonalContactsActions
    /// Message is offered outside the person's own chat only.
    let showsMessage: Bool
    let finish: (Outcome) -> Void

    @ObservedObject private var store: PersonalContactsStore
    /// The contact as loaded into the form, the draft and the line shown
    /// (`PersonalContactCardSession`): every diff and revision fence comes
    /// from here, never from the store's newer copy.
    @State private var session: PersonalContactCardSession
    @State private var busy = false
    @State private var messageFailed = false
    /// "Message assistant": its own state, so it never blocks the form or dismiss.
    @State private var assistant = ContactAssistantInitiatorFlow()
    @State private var assistantTask: Task<Void, Never>?
    @State private var confirmingRemove = false
    @State private var profile: HomeGroupCandidate?
    @State private var art: AtumAvatarArt?
    @FocusState private var focus: PersonalContactsEditorField?
    @Environment(\.colorScheme) private var scheme

    init(design: LiveDesign, request: PersonalContactCardRequest, actions: PersonalContactsActions,
         showsMessage: Bool, finish: @escaping (Outcome) -> Void) {
        self.design = design
        self.request = request
        self.actions = actions
        self.showsMessage = showsMessage
        self.finish = finish
        _store = ObservedObject(wrappedValue: actions.store)
        _session = State(initialValue: PersonalContactCardSession(
            subject: request.subject, opening: actions.store.contact(forSubject: request.subject),
            fromSearch: request.fromSearch))
        _profile = State(initialValue: request.profile)
    }

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private let avatarSize: CGFloat = 72

    private var saved: PersonalContact? { session.base }
    private var isCreating: Bool { session.isCreating }
    /// The subject's live state may move on without touching the form.
    private var subjectUnavailable: Bool {
        guard let base = session.base else { return false }
        return (store.contact(id: base.contactId) ?? base).subject.state == .unavailable
    }
    private var subject: NativeMatrixUser? { try? NativeMatrixUser(request.subject) }

    var body: some View {
        cardNavigation
            .onChange(of: store.state) { _, state in
                if state == .unavailable { finish(.unavailable) }
            }
            .onChange(of: actions.accountGeneration) { _, _ in finish(.closed) }
            // A late assistant answer never lands on another person or a closed card.
            .onChange(of: request.subject) { _, _ in cancelAssistant() }
            .onChange(of: offersAssistant) { _, offered in
                if !offered { cancelAssistant() }
            }
            .onDisappear { cancelAssistant() }
            .task(id: request.subject) { await loadProfile() }
            .task(id: profile?.avatarURL) { await loadAvatar() }
            .requestingHandles([request.subject], from: actions.handles)
            .task(id: reachTaskID) { await prepareAssistantReach() }
    }

    private var cardNavigation: some View {
        NavigationStack {
            Form {
                headerSection
                if let notice = session.notice, notice.field == nil { noticeSection(notice) }
                aliasSection
                relationshipSection
                noteSection
                if !isCreating, let reach = actions.assistantReach {
                    PersonalContactAssistantReachSection(design: design, subject: request.subject,
                                                         personName: displayName, context: reach)
                }
                if !isCreating { removeSection }
            }
            .scrollContentBackground(.hidden)
            .background(atum.color(.ground, scheme: scheme))
            .scrollDismissesKeyboard(.interactively)
            .phoneScreenName(copy(isCreating ? .addAction : .openCardAction))
            .disabled(busy)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(copy(.cancelAction)) {
                        cancelAssistant()
                        finish(.closed)
                    }
                        .accessibilityIdentifier("contact.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ProgressView()
                    } else {
                        Button(copy(isCreating ? .saveAction : .doneAction)) { save() }
                            .disabled(!canSave)
                            .accessibilityIdentifier("contact.save")
                    }
                }
            }
        }
        .atumDesign(visual: atum)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(busy || PersonalContactsEditor.isDirty(session.fields, baseline: baseline)
                                    && !isPristineCreate)
        .accessibilityIdentifier("contact.card")
        .alert(copy(.removeConfirmTitle), isPresented: $confirmingRemove) {
            Button(copy(.removeAction), role: .destructive) { remove() }
            Button(copy(.cancelAction), role: .cancel) {}
        } message: {
            Text(verbatim: copy(.removeConfirmBody))
        }
    }

    private var reachTaskID: String {
        "reach|" + request.subject + "|" + (actions.assistantReach?.taskKey ?? "")
    }

    private func loadProfile() async {
        // The card's header always reads the person's own profile.
        guard actions.isCurrent() else { return }
        let fresh = await actions.profile(request.subject)
        guard actions.isCurrent(), let fresh else { return }
        profile = fresh
    }

    private func loadAvatar() async {
        art = nil
        guard let uri = profile?.avatarURL, let load = actions.loadMatrixThumbnail,
              let bytes = await load(uri, AtumAvatar.thumbnailPixelSide(for: avatarSize)),
              !Task.isCancelled else { return }
        art = await AtumAvatarArt.load(data: bytes, pixelSide: AtumAvatar.thumbnailPixelSide(for: avatarSize))
    }

    private func prepareAssistantReach() async {
        guard let reach = actions.assistantReach, actions.isCurrent() else { return }
        await PersonalContactAssistantReachSection.prepare(reach)
    }

    // MARK: Sections

    private var headerSection: some View {
        Section {
            VStack(spacing: atum.kit.space(.s2)) {
                AtumAvatar(kind: .person, name: displayName, art: art, size: avatarSize)
                Text(verbatim: displayName)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                if let handle = handleLine {
                    Text(verbatim: handle)
                        .font(.subheadline)
                        .foregroundStyle(atum.color(.muted, scheme: scheme))
                }
                if subjectUnavailable {
                    PersonalContactCapsule(design: design, text: copy(.subjectUnavailableBadge), tone: .warning)
                    Text(verbatim: copy(.subjectUnavailableDetail))
                        .font(.footnote)
                        .foregroundStyle(atum.color(.muted, scheme: scheme))
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("contact.unavailable")
                } else {
                    if showsMessage, actions.message != nil {
                        Button(action: message) {
                            Label(copy(.messageAction), image: atum.symbol(.messageCircle))
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(assistant.isInFlight)
                        .accessibilityIdentifier("contact.message")
                        if messageFailed {
                            Text(verbatim: PersonalContactsCopy.startFailed(design: design))
                                .font(.footnote)
                                .foregroundStyle(atum.color(.danger, scheme: scheme))
                        }
                    }
                    if offersAssistant { messageAssistantButton }
                }
                Text(verbatim: copy(.privateHint))
                    .font(.footnote)
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
        }
    }

    /// REQ-A-TALKS-TO-B-BOT-INITIATOR-01: the calm secondary action under
    /// Message. While it runs it says what is happening and ignores taps;
    /// a refusal is one quiet line under it, cleared by the next tap.
    @ViewBuilder private var messageAssistantButton: some View {
        let status = assistant.statusKey.map { assistantText($0) }
        Button(action: messageAssistant) {
            Group {
                if let status {
                    HStack(spacing: atum.kit.space(.s2)) {
                        ProgressView()
                        Text(verbatim: status)
                    }
                } else {
                    Label(assistantText(.messageAssistantAction), image: atum.symbol(.sparkles))
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .disabled(busy || assistant.isInFlight)
        .accessibilityLabel(Text(verbatim: status ?? assistantText(.messageContactAssistantAccessibility,
                                                                    arguments: [.text(displayName)])))
        .accessibilityIdentifier("contacts.detail.messageAssistant")
        if let key = assistant.errorKey {
            Text(verbatim: assistantText(key))
                .font(.footnote)
                .foregroundStyle(atum.color(.muted, scheme: scheme))
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("contacts.detail.messageAssistant.error")
        }
    }

    private func noticeSection(_ notice: PersonalContactsNotice) -> some View {
        Section {
            Label {
                Text(verbatim: copy(notice.copyKey))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
            } icon: {
                Image(atum.symbol(notice.isInformational ? .info : .alertCircle))
                    .foregroundStyle(notice.isInformational ? atum.color(.muted, scheme: scheme)
                                                            : atum.color(.danger, scheme: scheme))
            }
            .accessibilityIdentifier("contact.notice")
        }
        .listRowBackground(notice.isInformational ? atum.color(.cell, scheme: scheme)
                                                  : atum.kitColor(.dangerFill, scheme: scheme))
    }

    private var aliasSection: some View {
        Section {
            field(.alias, placeholder: copy(.aliasPlaceholder))
        } header: {
            Text(verbatim: copy(.aliasLabel))
        } footer: {
            inlineNotice(for: .alias)
        }
        .listRowBackground(atum.color(.cell, scheme: scheme))
    }

    private var relationshipSection: some View {
        Section {
            field(.relationship, placeholder: copy(.relationshipPlaceholder))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: atum.kit.space(.s2)) {
                    ForEach(PersonalContactRelationshipPreset.allCases, id: \.self) { preset in
                        presetChip(preset)
                    }
                }
                .padding(.vertical, atum.kit.space(.s1))
            }
            .accessibilityIdentifier("contact.presets")
        } header: {
            Text(verbatim: copy(.relationshipLabel))
        } footer: {
            VStack(alignment: .leading, spacing: atum.kit.space(.s1)) {
                inlineNotice(for: .relationship)
                Text(verbatim: copy(.relationshipHelper))
            }
        }
        .listRowBackground(atum.color(.cell, scheme: scheme))
    }

    private var noteSection: some View {
        Section {
            field(.note, placeholder: copy(.notePlaceholder))
        } header: {
            Text(verbatim: copy(.noteLabel))
        } footer: {
            inlineNotice(for: .note)
        }
        .listRowBackground(atum.color(.cell, scheme: scheme))
    }

    private var removeSection: some View {
        Section {
            Button(role: .destructive) { confirmingRemove = true } label: {
                Label(copy(.removeAction), image: atum.symbol(.trash))
                    .frame(minHeight: 44)
            }
            .accessibilityIdentifier("contact.remove")
        }
        .listRowBackground(atum.color(.cell, scheme: scheme))
    }

    private func field(_ field: PersonalContactsEditorField, placeholder: String) -> some View {
        let binding = Binding<String>(get: { session.fields[field] }, set: { value in
            session.fields[field] = value
            if session.notice?.field == field || session.notice == .noChanges { session.notice = nil }
        })
        return HStack(alignment: field == .note ? .top : .center, spacing: atum.kit.space(.s2)) {
            Group {
                if field == .note {
                    TextField(placeholder, text: binding, axis: .vertical)
                        .lineLimit(3...12)
                } else {
                    TextField(placeholder, text: binding)
                        .submitLabel(.next)
                        .onSubmit { focus = field == .alias ? .relationship : .note }
                }
            }
            .focused($focus, equals: field)
            .foregroundStyle(atum.color(.ink, scheme: scheme))
            .accessibilityLabel(Text(verbatim: copy(label(for: field))))
            .accessibilityIdentifier("contact.field.\(field.rawValue)")
            if !session.fields[field].isEmpty {
                Button {
                    binding.wrappedValue = ""
                } label: {
                    // A 44 pt target around the small glyph (HIG, AX sizes).
                    Image(atum.symbol(.close))
                        .font(.footnote)
                        .foregroundStyle(atum.color(.muted, scheme: scheme))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: copy(.clearFieldAction)))
                .accessibilityIdentifier("contact.clear.\(field.rawValue)")
            }
        }
        .frame(minHeight: 44)
    }

    private func presetChip(_ preset: PersonalContactRelationshipPreset) -> some View {
        let word = copy(preset.copyKey)
        let selected = session.fields.relationship.trimmingCharacters(in: .whitespacesAndNewlines) == word
        return Button {
            session.fields.relationship = word
            if session.notice?.field == .relationship || session.notice == .noChanges { session.notice = nil }
        } label: {
            // The capsule is drawn at 32 pt inside a 44 pt tap target.
            Text(verbatim: word)
                .font(.subheadline)
                .foregroundStyle(selected ? atum.kitColor(.onInk, scheme: scheme) : atum.color(.ink, scheme: scheme))
                .padding(.horizontal, atum.kit.space(.s3))
                .frame(minHeight: 32)
                .background(selected ? atum.kitColor(.ink, scheme: scheme) : atum.kitColor(.fillQuiet, scheme: scheme),
                            in: Capsule())
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("contact.preset.\(preset.rawValue)")
    }

    @ViewBuilder private func inlineNotice(for field: PersonalContactsEditorField) -> some View {
        if let notice = session.notice, notice.field == field {
            Text(verbatim: copy(notice.copyKey))
                .foregroundStyle(atum.color(.danger, scheme: scheme))
                .accessibilityIdentifier("contact.fieldNotice.\(field.rawValue)")
        }
    }

    // MARK: Values

    private var baseline: PersonalContactsEditorBaseline? { session.baseline }

    /// A new card with nothing typed yet may be swiped away freely.
    private var isPristineCreate: Bool { isCreating && session.fields == PersonalContactsEditorFields() }

    private var canSave: Bool {
        guard !busy, subject != nil else { return false }
        return isCreating || PersonalContactsEditor.isDirty(session.fields, baseline: baseline)
    }

    private var displayName: String {
        if let alias = saved?.alias { return alias }
        if let name = profile?.name ?? request.profile?.name, !name.isEmpty { return name }
        if let handle = verifiedHandle { return "@" + handle }
        return PeopleNameWords.person(nil, userID: request.subject)
    }

    private var verifiedHandle: String? {
        profile?.handle ?? request.profile?.handle ?? actions.handles?.handle(request.subject)
    }

    private var handleLine: String? { PersonHandleText.line(verifiedHandle, name: displayName) }

    /// Saved Atum people only, never oneself, and only where Message shows.
    private var offersAssistant: Bool {
        guard showsMessage, let saved else { return false }
        return ContactAssistantInitiatorFlow.isOffered(
            subject: request.subject, ownUserID: actions.ownUserID,
            isSavedContact: store.contact(forSubject: request.subject)?.contactId == saved.contactId,
            subjectUnavailable: subjectUnavailable, hasAction: actions.messageAssistant != nil)
    }

    private func assistantText(_ key: ContactAssistantInitiatorCopy.Key,
                               arguments: [ContactAssistantInitiatorCopy.Argument] = []) -> String {
        ContactAssistantInitiatorText.text(design, key, arguments: arguments)
    }

    private func label(for field: PersonalContactsEditorField) -> PersonalContactsCopyKey {
        switch field {
        case .alias: .aliasLabel
        case .relationship: .relationshipLabel
        case .note: .noteLabel
        }
    }

    private func copy(_ key: PersonalContactsCopyKey) -> String {
        PersonalContactsCopy.text(key, design: design)
    }

    // MARK: Actions

    private func save() {
        guard let subject, actions.isCurrent() else { return }
        switch session.submission() {
        case let .failure(stop):
            session.notice = stop
            if let field = stop.field { focus = field }
        case let .success(submission):
            cancelAssistant()
            busy = true
            session.notice = nil
            Task { @MainActor in
                defer { busy = false }
                switch submission {
                case let .create(alias, relationship, note):
                    await create(subject, alias: alias, relationship: relationship, note: note)
                case let .update(contactId, expectedRevision, alias, relationship, note):
                    await update(contactId, expectedRevision: expectedRevision,
                                 alias: alias, relationship: relationship, note: note)
                }
            }
        }
    }

    private func create(_ subject: NativeMatrixUser, alias: String?, relationship: String?, note: String?) async {
        guard actions.isCurrent() else { return finish(.closed) }
        if store.bookRevision == nil {
            await store.refresh()
            guard actions.isCurrent() else { return finish(.closed) }
        }
        guard store.state != .unavailable else { return finish(.unavailable) }
        guard store.bookRevision != nil else {
            session.notice = .unavailable
            return
        }
        var retried = false
        while true {
            guard actions.isCurrent() else { return finish(.closed) }
            do {
                _ = try await store.save(subjectMatrixUser: subject, alias: alias,
                                         relationship: relationship, note: note)
                guard actions.isCurrent() else { return finish(.closed) }
                return finish(.saved)
            } catch let failure as PersonalContactsFailure {
                guard actions.isCurrent() else { return finish(.closed) }
                if !retried, PersonalContactCardSession.shouldRetryCreate(after: failure) {
                    // Only the book's revision moved; the store adopted it.
                    retried = true
                    continue
                }
                if store.state == .unavailable { return finish(.unavailable) }
                session.settle(failure, operation: .create)
                return
            } catch {
                session.notice = .unavailable
                return
            }
        }
    }

    /// Fenced on the revision the form was loaded from, so a newer edit made
    /// elsewhere comes back as a conflict instead of being overwritten.
    private func update(_ contactId: NativeID, expectedRevision: Int, alias: PersonalContactFieldPatch,
                        relationship: PersonalContactFieldPatch, note: PersonalContactFieldPatch) async {
        guard actions.isCurrent() else { return finish(.closed) }
        do {
            _ = try await store.update(contactId: contactId, expectedRevision: expectedRevision,
                                       alias: alias, relationship: relationship, note: note)
            guard actions.isCurrent() else { return finish(.closed) }
            finish(.saved)
        } catch let failure as PersonalContactsFailure {
            guard actions.isCurrent() else { return finish(.closed) }
            settleAndRefresh(failure, operation: .update)
        } catch {
            session.notice = .unavailable
        }
    }

    /// Removes exactly the version the person saw (a newer one is a conflict).
    private func remove() {
        guard let removal = session.removal, actions.isCurrent() else { return }
        cancelAssistant()
        busy = true
        session.notice = nil
        Task { @MainActor in
            defer { busy = false }
            guard actions.isCurrent() else { return finish(.closed) }
            do {
                _ = try await store.remove(contactId: removal.contactId, expectedRevision: removal.expectedRevision)
                guard actions.isCurrent() else { return finish(.closed) }
                finish(.removed)
            } catch let failure as PersonalContactsFailure {
                guard actions.isCurrent() else { return finish(.closed) }
                settleAndRefresh(failure, operation: .remove)
            } catch {
                session.notice = .unavailable
            }
        }
    }

    /// A refused update or remove (`PersonalContactCardSession.settle`): a
    /// conflict reloads the form from its current contact; a removed contact
    /// detaches the card into create mode with the draft intact, and the
    /// book is read again in the background.
    private func settleAndRefresh(_ failure: PersonalContactsFailure, operation: PersonalContactsEditing.Operation) {
        session.settle(failure, operation: operation)
        if session.isCreating {
            Task { @MainActor in
                guard actions.isCurrent() else { return }
                await store.refresh()
            }
        }
    }

    private func messageAssistant() {
        guard let start = actions.messageAssistant, offersAssistant, !busy, actions.isCurrent(),
              let ticket = assistant.begin(subject: request.subject) else { return }
        messageFailed = false
        assistantTask = Task { @MainActor in
            let result = await start(ticket.subject) { assistant.accepted(ticket) }
            // Dismissed or moved to another person: `cancelAssistant` already settled it.
            guard !Task.isCancelled else { return }
            guard actions.isCurrent() else { return finish(.closed) }
            if case let .open(roomID) = assistant.settle(result, ticket: ticket, currentSubject: request.subject) {
                finish(.messaged(roomID))
            }
        }
    }

    private func cancelAssistant() {
        assistantTask?.cancel()
        assistantTask = nil
        assistant.reset()
    }

    private func message() {
        guard let send = actions.message, !busy, !assistant.isInFlight, actions.isCurrent() else { return }
        busy = true
        messageFailed = false
        Task { @MainActor in
            defer { busy = false }
            guard actions.isCurrent() else { return finish(.closed) }
            let result = await send(request.subject)
            guard actions.isCurrent() else { return finish(.closed) }
            if case let .openRoom(roomID) = result {
                finish(.messaged(roomID))
            } else {
                messageFailed = true
            }
        }
    }
}

// MARK: - Chat info (one-to-one Personal chat)

/// "Personal contact" in a person chat's info panel: what you saved about
/// them and Edit contact details, or Save to Contacts. It says nothing until
/// the book has been read in full, so a failed read never claims "not saved".
struct PersonalContactChatInfoSection: View {
    let design: LiveDesign
    let peerUserID: String
    let peerName: String
    let actions: PersonalContactsActions
    let rowBackground: Color

    @ObservedObject private var store: PersonalContactsStore
    @State private var card: PersonalContactCardRequest?
    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    init(design: LiveDesign, peerUserID: String, peerName: String, actions: PersonalContactsActions,
         rowBackground: Color) {
        self.design = design
        self.peerUserID = peerUserID
        self.peerName = peerName
        self.actions = actions
        self.rowBackground = rowBackground
        _store = ObservedObject(wrappedValue: actions.store)
    }

    var body: some View {
        if let contact = store.contact(forSubject: peerUserID) {
            Section {
                if let alias = contact.alias { fact(.aliasLabel, alias, id: "alias") }
                if let relationship = contact.relationship { fact(.relationshipLabel, relationship, id: "relationship") }
                if let note = contact.note { fact(.noteLabel, note, id: "note") }
                if contact.subject.state == .unavailable {
                    PersonalContactCapsule(design: design, text: copy(.subjectUnavailableBadge), tone: .warning)
                }
                openButton(copy(.chatInfoEditPrompt), glyph: .pencil, id: "info.contact.edit")
            } header: {
                Text(verbatim: copy(.chatInfoSectionTitle))
            }
            .listRowBackground(rowBackground)
        } else if store.hasCompleteSnapshot {
            Section {
                openButton(copy(.chatInfoSavePrompt), glyph: .user, id: "info.contact.save")
            } header: {
                Text(verbatim: copy(.chatInfoSectionTitle))
            }
            .listRowBackground(rowBackground)
        }
    }

    private func fact(_ label: PersonalContactsCopyKey, _ value: String, id: String) -> some View {
        VStack(alignment: .leading, spacing: atum.kit.space(.s1)) {
            Text(verbatim: copy(label))
                .font(.caption)
                .foregroundStyle(atum.color(.muted, scheme: scheme))
            Text(verbatim: value)
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .lineLimit(id == "note" ? 4 : 2)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("info.contact.\(id)")
    }

    private func openButton(_ title: String, glyph: AtumGlyph, id: String) -> some View {
        Button {
            card = PersonalContactCardRequest(subject: peerUserID,
                                              profile: HomeGroupCandidate(id: peerUserID, name: peerName, kind: .person))
        } label: {
            HStack(spacing: atum.kit.space(.s3)) {
                Image(atum.symbol(glyph))
                Text(verbatim: title)
            }
            .foregroundStyle(atum.color(.ink, scheme: scheme))
            .frame(minHeight: 44)
        }
        .accessibilityIdentifier(id)
        // On the row, so the info panel's own dialogs keep their host.
        .atumSheet(item: $card) { request in
            PersonalContactDetailSheet(design: design, request: request, actions: actions,
                                       showsMessage: false) { _ in card = nil }
        }
    }

    private func copy(_ key: PersonalContactsCopyKey) -> String {
        PersonalContactsCopy.text(key, design: design)
    }
}
