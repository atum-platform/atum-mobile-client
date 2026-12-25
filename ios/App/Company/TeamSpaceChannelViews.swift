import AtumNativeAPI
import SwiftUI

// Team Space wave 1 (phone) screens. Behaviour follows Mattermost mobile
// (github.com/mattermost/mattermost-mobile, `app/screens/`):
// - Browse channels (`browse_channels`): search, Public / Archived filter, tap a
//   channel to join it and land in it; "+" creates.
// - Create a channel (`create_or_edit_channel`): name, purpose, header, and
//   public or private (chosen once); a private channel can start with people.
// - Members (`manage_channel_members`): who is in the channel, owner tag,
//   pending invitations (labelled only), Remove for those who may; Add people.
// - Edit (`edit_channel`): rename, purpose, header; visibility changes only
//   through Channel info's Convert rows.
// - Channel info (`channel_info`): Members, Add people, Edit, Convert to
//   private / public (where the platform advertises it), then Leave, Archive
//   (read-only, history kept) and Restore at the bottom.
// The look follows the app's Kit (airy grouped rows, one action per row);
// faces are the app squircle inside Team Space (owner, 2026-12-01).
// Every command goes through `TeamSpaceChannelStore`, which decides it on a
// fresh platform read; nothing here holds authority.

/// What a channel's chrome needs for the wave 1 controls. Nil (channel
/// admission off, or no admitted snapshot yet) draws none of them.
struct TeamSpaceChannelHooks {
    let store: TeamSpaceChannelStore
    let companyID: String
    let channelID: String
    /// The company roster (names, handles, faces), keyed by member ref in `CompanyMemberRow.id`.
    let roster: () -> [CompanyMemberRow]
    let openRoom: (String) -> Void
    /// The viewer is no longer in the channel (left it): close it.
    let onExit: () -> Void

    @MainActor var snapshot: CompanyAdmittedChannelSnapshot? { store.snapshot(companyID: companyID, channelID: channelID) }
}

/// What Workplace's channel list needs for Browse and the admission-aware create.
struct TeamSpaceChannelListHooks {
    let store: TeamSpaceChannelStore
    let roster: (_ companyID: String) -> [CompanyMemberRow]
    /// Whether the viewer may create a channel in the company (the platform still decides).
    let canCreate: (_ companyID: String) -> Bool
}

@MainActor
enum TeamSpaceChannelText {
    /// The one status line for a result; nil when it was done.
    static func failure(_ result: TeamSpaceChannelResult, team: TeamSpaceCopy, copy: CompanyCopy) -> String? {
        switch result {
        case .done: nil
        case .preparing: team.settingUpChannel
        case let .refused(error): CompanyInviteText.error(error, team: team, copy: copy)
        case .unavailable: copy.text(CompanyCopyKey("unavailable"))
        }
    }

    /// A roster person's name by member ref, else the company's "Someone".
    static func name(_ memberRef: String, roster: [CompanyMemberRow], copy: CompanyCopy) -> String {
        roster.first(where: { $0.id == memberRef })?.name ?? copy.text(CompanyCopyKey("someone"))
    }
}

// MARK: The channel's glyph

/// "#" for a public channel, a lock for a private one, as in Slack and Mattermost.
struct TeamSpaceChannelGlyph: View {
    let design: LiveDesign
    let visibility: CompanyChannelVisibility
    var font: Font = .body

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        Group {
            if visibility == .private {
                Image(atum.symbol(.lock))
            } else {
                Text(verbatim: "#")
            }
        }
        .font(font)
        .foregroundStyle(atum.color(.muted, scheme: scheme))
        .accessibilityHidden(true)
    }
}

// MARK: Browse channels

struct TeamSpaceBrowseChannelsView: View {
    let design: LiveDesign
    let companyID: String
    let hooks: TeamSpaceChannelListHooks
    /// Opens a channel's room once this phone is in it.
    let openRoom: (String) -> Void

    @State private var query = ""
    @State private var filter = CompanyChannelBrowseFilter.notJoined
    @State private var joiningID: String?
    @State private var failure: String?
    @State private var showsCreate = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var team: TeamSpaceCopy { TeamSpaceCopy(design: design) }
    private var copy: CompanyCopy { CompanyCopy(design: design) }
    private var store: TeamSpaceChannelStore { hooks.store }

    private var rows: [CompanyPublicChannel]? {
        store.browses[companyID].map {
            CompanyChannelBrowse.rows($0, filter: filter, query: query, locale: Locale(identifier: design.locale))
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker(selection: $filter) {
                        Text(verbatim: team.browseFilterPublic).tag(CompanyChannelBrowseFilter.notJoined)
                        Text(verbatim: team.browseFilterArchived).tag(CompanyChannelBrowseFilter.archived)
                    } label: {
                        Text(verbatim: team.browseTitle)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: atum.kit.space(.s1), leading: 0, bottom: atum.kit.space(.s1), trailing: 0))
                    .accessibilityIdentifier("company.browse.filter")
                }
                if let failure {
                    Section {
                        Text(verbatim: failure)
                            .font(.footnote)
                            .foregroundStyle(atum.color(.danger, scheme: scheme))
                            .accessibilityIdentifier("company.browse.error")
                    }
                }
                content
            }
            .searchable(text: $query, prompt: Text(verbatim: team.browseSearchLabel))
            .refreshable { await store.loadBrowse(companyID: companyID) }
            .phoneScreenName(team.browseTitle)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { atum.barIcon(.close) }
                        .accessibilityLabel(design.text("desktop.common.close"))
                        .accessibilityIdentifier("company.browse.close")
                }
                if hooks.canCreate(companyID) {
                    ToolbarItem(placement: .primaryAction) {
                        Button { showsCreate = true } label: { atum.barIcon(.plus) }
                            .accessibilityLabel(Text(verbatim: team.createChannelItem))
                            .accessibilityIdentifier("company.browse.create")
                    }
                }
            }
            .navigationDestination(isPresented: $showsCreate) {
                TeamSpaceCreateChannelView(design: design, companyID: companyID, hooks: hooks) { roomID in
                    dismiss()
                    if let roomID { openRoom(roomID) }
                }
            }
        }
        .task(id: companyID) { await store.loadBrowse(companyID: companyID) }
        .accessibilityIdentifier("company.browse")
    }

    @ViewBuilder
    private var content: some View {
        if let rows {
            if rows.isEmpty {
                Section {
                    Text(verbatim: query.isEmpty ? team.browseNone : team.browseEmpty)
                        .font(.subheadline)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .frame(maxWidth: .infinity, minHeight: 88)
                        .multilineTextAlignment(.center)
                        .listRowBackground(Color.clear)
                        .accessibilityIdentifier("company.browse.empty")
                }
            } else {
                Section {
                    ForEach(rows) { channel in row(channel) }
                }
            }
        } else if store.browseFailed.contains(companyID) {
            Section {
                Text(verbatim: team.browseLoadFailed)
                    .font(.subheadline)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                Button(copy.text(CompanyCopyKey("retry"))) {
                    Task { await store.loadBrowse(companyID: companyID) }
                }
                .accessibilityIdentifier("company.browse.retry")
            }
        } else {
            Section { ProgressView().frame(maxWidth: .infinity, minHeight: 88) }
                .listRowBackground(Color.clear)
        }
    }

    private func row(_ channel: CompanyPublicChannel) -> some View {
        Button { open(channel) } label: {
            HStack(alignment: .top, spacing: atum.kit.space(.s3)) {
                TeamSpaceChannelGlyph(design: design, visibility: .public, font: .title3)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: atum.kit.space(.s1)) {
                    Text(verbatim: copy.channelName(channel.displayName, isDefault: channel.isDefault))
                        .font(.body.weight(.semibold))
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .lineLimit(1)
                    if !channel.purpose.isEmpty {
                        Text(verbatim: channel.purpose)
                            .font(.subheadline)
                            .foregroundStyle(atum.color(.soft, scheme: scheme))
                            .lineLimit(2)
                    }
                    Text(verbatim: copy.memberCount(channel.memberCount))
                        .font(.footnote)
                        .foregroundStyle(atum.color(.muted, scheme: scheme))
                }
                Spacer(minLength: 8)
                if joiningID == channel.id.rawValue {
                    ProgressView().accessibilityLabel(Text(verbatim: team.working))
                } else if channel.joined {
                    Text(verbatim: team.joinedBadge)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                }
            }
            .padding(.vertical, atum.kit.space(.s2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(joiningID != nil || channel.state == .archived && !channel.joined)
        .accessibilityElement(children: .combine)
        .accessibilityHint(Text(verbatim: channel.joined ? "" : team.joinChannel))
        .accessibilityIdentifier("company.browse.row." + channel.id.rawValue)
    }

    private func open(_ channel: CompanyPublicChannel) {
        guard joiningID == nil else { return }
        joiningID = channel.id.rawValue
        failure = nil
        Task { @MainActor in
            let result = await store.join(companyID: companyID, channel: channel)
            joiningID = nil
            switch result {
            case let .done(roomID):
                dismiss()
                if let roomID { openRoom(roomID) }
            default:
                failure = TeamSpaceChannelText.failure(result, team: team, copy: copy)
            }
        }
    }
}

// MARK: Create a channel

struct TeamSpaceCreateChannelView: View {
    let design: LiveDesign
    let companyID: String
    let hooks: TeamSpaceChannelListHooks
    /// The new channel's room when this phone is already in it.
    let onCreated: (String?) -> Void

    @State private var name = ""
    @State private var purpose = ""
    @State private var header = ""
    @State private var visibility = CompanyChannelVisibility.public
    @State private var picked = Set<String>()
    @State private var peopleQuery = ""
    @State private var attempted = false
    @State private var isCreating = false
    @State private var failure: String?
    @FocusState private var nameFocused: Bool
    @Environment(\.colorScheme) private var scheme

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var team: TeamSpaceCopy { TeamSpaceCopy(design: design) }
    private var copy: CompanyCopy { CompanyCopy(design: design) }

    private var problem: String? {
        if CompanyChannelText.purpose(purpose) == nil { return team.channelPurposeTooLong }
        switch CompanyChannelName.problem(name) {
        case .required: return attempted ? team.channelNameRequired : nil
        case .tooLong: return team.channelNameTooLong
        case nil: return nil
        }
    }

    /// Active company members other than the viewer, filtered by the people search.
    private var people: [CompanyMemberRow] {
        let needle = peopleQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return hooks.roster(companyID).filter { person in
            CompanyMemberRosterPolicy.canAddToChannel(
                memberID: person.id, memberState: person.memberState, isSelf: person.isSelf
            )
                && (needle.isEmpty || person.name.localizedCaseInsensitiveContains(needle)
                    || (person.handle?.localizedCaseInsensitiveContains(needle) ?? false))
        }
    }

    private var canSubmit: Bool {
        !isCreating && CompanyChannelName.normalized(name) != nil && CompanyChannelText.purpose(purpose) != nil
            && CompanyChannelText.topic(header) != nil
    }

    var body: some View {
        Form {
            Section {
                TextField(text: $name, prompt: Text(verbatim: team.channelNamePlaceholder)) {
                    Text(verbatim: team.channelNameLabel)
                }
                .focused($nameFocused)
                .submitLabel(.next)
                .accessibilityLabel(Text(verbatim: team.channelNameLabel))
                .accessibilityIdentifier("company.channel.create.name")
                TextField(text: $purpose, prompt: Text(verbatim: team.channelPurposePlaceholder), axis: .vertical) {
                    Text(verbatim: team.channelPurposeLabel)
                }
                .lineLimit(1...4)
                .accessibilityLabel(Text(verbatim: team.channelPurposeLabel + ", " + team.channelPurposeOptional))
                .accessibilityIdentifier("company.channel.create.purpose")
                TextField(text: $header, prompt: Text(verbatim: team.channelTopicLabel)) {
                    Text(verbatim: team.channelTopicLabel)
                }
                .accessibilityIdentifier("company.channel.create.header")
            } header: {
                Text(verbatim: team.createChannelBody)
                    .font(.subheadline)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .textCase(nil)
                    .fixedSize(horizontal: false, vertical: true)
            } footer: {
                if let text = problem ?? failure {
                    Text(verbatim: text)
                        .foregroundStyle(atum.color(.danger, scheme: scheme))
                        .accessibilityIdentifier("company.channel.create.error")
                }
            }

            Section {
                visibilityRow(.public, title: team.visibilityPublic, hint: team.visibilityPublicHint)
                visibilityRow(.private, title: team.visibilityPrivate, hint: team.visibilityPrivateHint)
            } header: {
                Text(verbatim: team.channelVisibilityLabel)
            }

            if visibility == .private {
                Section {
                    TextField(text: $peopleQuery, prompt: Text(verbatim: team.channelPeopleSearch)) {
                        Text(verbatim: team.channelPeopleSearch)
                    }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("company.channel.create.people.search")
                    ForEach(people) { person in
                        Button { toggle(person.id) } label: {
                            TeamSpacePersonRow(design: design, person: person, size: 32) {
                                Image(atum.symbol(picked.contains(person.id) ? .checkCircle : .circle))
                                    .foregroundStyle(atum.color(picked.contains(person.id) ? .ink : .muted,
                                                                scheme: scheme))
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(picked.contains(person.id) ? .isSelected : [])
                        .accessibilityIdentifier("company.channel.create.person." + person.id)
                    }
                } header: {
                    Text(verbatim: team.addPeopleTitle)
                }
            }

            Section {
                Button(action: submit) {
                    HStack(spacing: atum.kit.space(.s2)) {
                        if isCreating { ProgressView() }
                        Text(verbatim: isCreating ? team.creatingChannel : team.createChannelSubmit)
                            .font(.body.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .disabled(!canSubmit)
                .accessibilityIdentifier("company.channel.create.submit")
            }
        }
        // No drawn title (owner, 29 Nov 2026): the screen's name is spoken only.
        .phoneScreenName(team.createChannelTitle)
        .onChange(of: name) { _, _ in failure = nil }
        .task { nameFocused = true }
        .accessibilityIdentifier("company.channel.create")
    }

    private func visibilityRow(_ value: CompanyChannelVisibility, title: String, hint: String) -> some View {
        Button { visibility = value } label: {
            HStack(alignment: .top, spacing: atum.kit.space(.s3)) {
                TeamSpaceChannelGlyph(design: design, visibility: value, font: .body)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: atum.kit.space(.s1)) {
                    Text(verbatim: title)
                        .font(.body)
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                    Text(verbatim: hint)
                        .font(.footnote)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if visibility == value {
                    Image(atum.symbol(.check)).foregroundStyle(atum.color(.ink, scheme: scheme))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(visibility == value ? .isSelected : [])
        .accessibilityIdentifier("company.channel.create.visibility." + value.rawValue)
    }

    private func toggle(_ ref: String) {
        if picked.contains(ref) { picked.remove(ref) } else { picked.insert(ref) }
    }

    private func submit() {
        attempted = true
        guard canSubmit else { return }
        isCreating = true
        failure = nil
        let people = visibility == .private ? Array(picked) : []
        Task { @MainActor in
            let result = await hooks.store.create(companyID: companyID, name: name, visibility: visibility,
                                                  purpose: purpose, header: header, people: people)
            isCreating = false
            switch result {
            case let .done(roomID):
                onCreated(roomID)
            case .preparing:
                // Created and admitted; the room is still being set up. Never offer a second create.
                onCreated(nil)
            default:
                failure = TeamSpaceChannelText.failure(result, team: team, copy: copy)
            }
        }
    }
}

// MARK: One person row

/// A person as Team Space lists them: squircle face, name, @handle, and a trailing control.
struct TeamSpacePersonRow<Trailing: View>: View {
    let design: LiveDesign
    let person: CompanyMemberRow
    var size: CGFloat = 36
    var loadMatrixThumbnail: ((String, Int) async -> Data?)? = nil
    var tags: [String] = []
    @ViewBuilder let trailing: () -> Trailing

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        HStack(spacing: atum.kit.space(.s3)) {
            MatrixFace(kind: .person, name: person.name, matrixURI: person.avatarURI, size: size,
                       loadMatrixThumbnail: loadMatrixThumbnail)
            VStack(alignment: .leading, spacing: atum.kit.space(.s1)) {
                Text(verbatim: person.name)
                    .font(.body)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .lineLimit(1)
                let line = ([person.handle.map { "@" + $0 }].compactMap { $0 } + tags).joined(separator: " · ")
                if !line.isEmpty {
                    Text(verbatim: line)
                        .font(.footnote)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            trailing()
        }
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }
}

// MARK: Members

struct TeamSpaceChannelMembersView: View {
    let design: LiveDesign
    let hooks: TeamSpaceChannelHooks
    var loadMatrixThumbnail: ((String, Int) async -> Data?)? = nil

    @State private var read: TeamSpaceChannelMembersRead?
    @State private var working: String?
    @State private var status: (text: String, isError: Bool)?
    @State private var confirmRemove: CompanyChannelAdmission?
    @State private var showsAdd = false
    @Environment(\.colorScheme) private var scheme

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var team: TeamSpaceCopy { TeamSpaceCopy(design: design) }
    private var copy: CompanyCopy { CompanyCopy(design: design) }

    var body: some View {
        let snapshot = hooks.snapshot
        let abilities = snapshot.map { hooks.store.abilities(companyID: hooks.companyID, snapshot: $0) } ?? .none
        let viewerRef = hooks.store.viewerRef(companyID: hooks.companyID)
        let roster = hooks.roster()
        List {
            if let status {
                Section {
                    Text(verbatim: status.text)
                        .font(.subheadline)
                        .foregroundStyle(atum.color(status.isError ? .danger : .ink, scheme: scheme))
                        .accessibilityIdentifier("company.channel.members.status")
                }
            }
            switch read {
            case let .loaded(members):
                Section {
                    ForEach(members.members.filter { [CompanyChannelAdmissionState.active, .invited, .revoking].contains($0.state) },
                            id: \.memberRef) { admission in
                        memberRow(admission, snapshot: snapshot, abilities: abilities, viewerRef: viewerRef,
                                  roster: roster)
                    }
                } header: {
                    Text(verbatim: copy.memberCount(members.active.count))
                }
            case .hidden:
                Section {
                    Text(verbatim: copy.memberCount(snapshot?.memberCount ?? 0))
                        .font(.body.weight(.semibold))
                    Text(verbatim: team.memberListHidden)
                        .font(.footnote)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("company.channel.members.hidden")
                }
            case .failed:
                Section {
                    Text(verbatim: team.membersLoadFailed)
                        .font(.subheadline)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                    Button(copy.text(CompanyCopyKey("retry"))) { Task { await load() } }
                }
            case nil:
                Section { ProgressView().frame(maxWidth: .infinity, minHeight: 88) }
                    .listRowBackground(Color.clear)
            }
        }
        .phoneScreenName(team.channelMembersTitle)
        .toolbar {
            if abilities.addPeople {
                ToolbarItem(placement: .primaryAction) {
                    Button { showsAdd = true } label: { atum.barIcon(.plus) }
                        .accessibilityLabel(Text(verbatim: team.addPeople))
                        .accessibilityIdentifier("company.channel.members.add")
                }
            }
        }
        .navigationDestination(isPresented: $showsAdd) {
            TeamSpaceAddChannelPeopleView(design: design, hooks: hooks, loadMatrixThumbnail: loadMatrixThumbnail,
                                          admitted: Set(admittedRefs))
        }
        .confirmationDialog(confirmRemove.map {
                                team.personRemoved(TeamSpaceChannelText.name($0.memberRef, roster: roster, copy: copy))
                            } ?? "",
                            isPresented: Binding(get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } }),
                            titleVisibility: .hidden) {
            if let admission = confirmRemove {
                Button(team.removeFromChannel, role: .destructive) { remove(admission, roster: roster) }
                    .accessibilityIdentifier("company.channel.members.confirm.remove")
            }
            Button(design.text("src.matrix.chat-copy.copies.cancel"), role: .cancel) {}
        }
        .task(id: hooks.channelID) { await load() }
        .refreshable { await load() }
        .accessibilityIdentifier("company.channel.members")
    }

    private var admittedRefs: [String] {
        if case let .loaded(members) = read { return members.members.filter { $0.state == .active || $0.state == .invited }.map(\.memberRef) }
        return []
    }

    private func memberRow(_ admission: CompanyChannelAdmission, snapshot: CompanyAdmittedChannelSnapshot?,
                           abilities: CompanyChannelAbilities, viewerRef: String?,
                           roster: [CompanyMemberRow]) -> some View {
        let person = roster.first(where: { $0.id == admission.memberRef })
            ?? CompanyMemberRow(id: admission.memberRef,
                                name: TeamSpaceChannelText.name(admission.memberRef, roster: roster, copy: copy),
                                handle: nil, role: "", state: nil,
                                memberState: Self.fallbackMemberState(for: admission.state),
                                isSelf: admission.memberRef == viewerRef)
        var tags = [String]()
        if admission.memberRef == viewerRef { tags.append(team.you) }
        if admission.memberRef == snapshot?.channel.ownerMemberRef { tags.append(team.channelOwnerTag) }
        if admission.state == .invited { tags.append(team.memberPending) }
        if admission.state == .revoking { tags.append(team.working) }
        let removable = snapshot.map { abilities.mayRemove(admission, viewerRef: viewerRef, snapshot: $0) } ?? false
        return TeamSpacePersonRow(design: design, person: person, loadMatrixThumbnail: loadMatrixThumbnail,
                                  tags: tags) {
            if working == admission.memberRef {
                ProgressView()
            } else if removable {
                Menu {
                    Button(role: .destructive) { confirmRemove = admission } label: {
                        Label {
                            Text(verbatim: team.removeFromChannel)
                        } icon: { Image(atum.symbol(.close)) }
                    }
                } label: {
                    Image(atum.symbol(.moreHorizontal))
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(Text(verbatim: team.removeFromChannel))
                .accessibilityIdentifier("company.channel.members.manage." + admission.memberRef)
            }
        }
        .swipeActions(edge: .trailing) {
            if removable {
                Button(role: .destructive) { confirmRemove = admission } label: {
                    Text(verbatim: team.removeFromChannel)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("company.channel.members.row." + admission.memberRef)
    }

    private static func fallbackMemberState(for state: CompanyChannelAdmissionState) -> CompanyMemberState {
        switch state {
        case .active: .active
        case .invited: .invited
        case .revoking: .revoking
        case .left, .removed: .removed
        }
    }

    private func load() async {
        read = await hooks.store.members(companyID: hooks.companyID, channelID: hooks.channelID)
    }

    private func remove(_ admission: CompanyChannelAdmission, roster: [CompanyMemberRow]) {
        guard working == nil else { return }
        working = admission.memberRef
        status = nil
        let name = TeamSpaceChannelText.name(admission.memberRef, roster: roster, copy: copy)
        Task { @MainActor in
            let result = await hooks.store.remove(companyID: hooks.companyID, channelID: hooks.channelID,
                                                  admission: admission)
            working = nil
            if case .done = result {
                status = (team.personRemoved(name), false)
            } else {
                status = (TeamSpaceChannelText.failure(result, team: team, copy: copy) ?? "", true)
            }
            // Always read the roster again: after a stale generation the next Remove
            // must capture the person's current admission, never the old one.
            await load()
        }
    }
}

// MARK: Add people

struct TeamSpaceAddChannelPeopleView: View {
    let design: LiveDesign
    let hooks: TeamSpaceChannelHooks
    var loadMatrixThumbnail: ((String, Int) async -> Data?)? = nil
    /// People already in the channel or invited to it, never offered again.
    var admitted: Set<String> = []

    @State private var query = ""
    @State private var added = Set<String>()
    @State private var working: String?
    @State private var status: (text: String, isError: Bool)?
    @Environment(\.colorScheme) private var scheme

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var team: TeamSpaceCopy { TeamSpaceCopy(design: design) }
    private var copy: CompanyCopy { CompanyCopy(design: design) }

    private var candidates: [CompanyMemberRow] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return hooks.roster().filter { person in
            CompanyMemberRosterPolicy.canAddToChannel(
                memberID: person.id, memberState: person.memberState,
                isSelf: person.isSelf, admitted: admitted
            )
                && (needle.isEmpty || person.name.localizedCaseInsensitiveContains(needle)
                    || (person.handle?.localizedCaseInsensitiveContains(needle) ?? false))
        }
    }

    var body: some View {
        List {
            if let status {
                Section {
                    Text(verbatim: status.text)
                        .font(.subheadline)
                        .foregroundStyle(atum.color(status.isError ? .danger : .ink, scheme: scheme))
                        .accessibilityIdentifier("company.channel.add.status")
                }
            }
            Section {
                if candidates.isEmpty {
                    Text(verbatim: team.addPeopleEmpty)
                        .font(.subheadline)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .frame(maxWidth: .infinity, minHeight: 88)
                        .listRowBackground(Color.clear)
                }
                ForEach(candidates) { person in
                    TeamSpacePersonRow(design: design, person: person, loadMatrixThumbnail: loadMatrixThumbnail) {
                        if working == person.id {
                            ProgressView()
                        } else if added.contains(person.id) {
                            Image(atum.symbol(.check)).foregroundStyle(atum.color(.soft, scheme: scheme))
                        } else {
                            Button { add(person) } label: {
                                Text(verbatim: team.addPersonAction)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(atum.color(.onInk, scheme: scheme))
                                    .padding(.horizontal, atum.kit.space(.s2))
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(atum.color(.actionStrong, scheme: scheme))
                            .disabled(working != nil)
                            .accessibilityLabel(Text(verbatim: team.addPersonAction + ": " + person.name))
                            .accessibilityIdentifier("company.channel.add.person." + person.id)
                        }
                    }
                }
            }
        }
        .searchable(text: $query, prompt: Text(verbatim: team.addPeopleSearch))
        .phoneScreenName(team.addPeopleTitle)
        .accessibilityIdentifier("company.channel.add")
    }

    private func add(_ person: CompanyMemberRow) {
        guard working == nil else { return }
        working = person.id
        status = nil
        Task { @MainActor in
            let result = await hooks.store.add(companyID: hooks.companyID, channelID: hooks.channelID,
                                               memberRef: person.id)
            working = nil
            if case .done = result {
                added.insert(person.id)
                status = (team.personInvited(person.name), false)
            } else {
                status = (TeamSpaceChannelText.failure(result, team: team, copy: copy) ?? "", true)
            }
        }
    }
}

// MARK: Edit (rename, purpose, header)

struct TeamSpaceChannelSettingsView: View {
    let design: LiveDesign
    let hooks: TeamSpaceChannelHooks

    @State private var name = ""
    @State private var purpose = ""
    @State private var header = ""
    @State private var loaded = false
    @State private var isSaving = false
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var team: TeamSpaceCopy { TeamSpaceCopy(design: design) }
    private var copy: CompanyCopy { CompanyCopy(design: design) }

    private var changed: Bool {
        guard let channel = hooks.snapshot?.channel else { return false }
        return CompanyChannelName.normalized(name) != channel.displayName
            || CompanyChannelText.purpose(purpose) != channel.purpose
            || CompanyChannelText.topic(header) != channel.topic
    }

    private var valid: Bool {
        CompanyChannelName.normalized(name) != nil && CompanyChannelText.purpose(purpose) != nil
            && CompanyChannelText.topic(header) != nil
    }

    var body: some View {
        Form {
            Section {
                TextField(text: $name, prompt: Text(verbatim: team.channelNamePlaceholder)) {
                    Text(verbatim: team.channelNameLabel)
                }
                .accessibilityLabel(Text(verbatim: team.channelNameLabel))
                .accessibilityIdentifier("company.channel.edit.name")
            } header: {
                Text(verbatim: team.channelNameLabel)
            }
            Section {
                TextField(text: $purpose, prompt: Text(verbatim: team.channelPurposePlaceholder), axis: .vertical) {
                    Text(verbatim: team.channelPurposeLabel)
                }
                .lineLimit(2...6)
                .accessibilityIdentifier("company.channel.edit.purpose")
            } header: {
                Text(verbatim: team.channelPurposeLabel)
            }
            Section {
                TextField(text: $header, prompt: Text(verbatim: team.channelTopicLabel), axis: .vertical) {
                    Text(verbatim: team.channelTopicLabel)
                }
                .lineLimit(1...3)
                .accessibilityIdentifier("company.channel.edit.header")
            } header: {
                Text(verbatim: team.channelTopicLabel)
            } footer: {
                if let failure {
                    Text(verbatim: failure)
                        .foregroundStyle(atum.color(.danger, scheme: scheme))
                        .accessibilityIdentifier("company.channel.edit.error")
                }
            }
            if let visibility = hooks.snapshot?.channel.visibility {
                Section {
                    HStack(spacing: atum.kit.space(.s3)) {
                        TeamSpaceChannelGlyph(design: design, visibility: visibility)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: atum.kit.space(.s1)) {
                            Text(verbatim: visibility == .private ? team.detailsPrivateLine : team.detailsPublicLine)
                                .font(.body)
                            // Where the platform converts visibility, Channel info offers it instead.
                            if !hooks.store.visibilityConversion.contains(hooks.companyID) {
                                Text(verbatim: team.detailsVisibilityFixed)
                                    .font(.footnote)
                                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("company.channel.edit.visibility")
                }
            }
        }
        .phoneScreenName(team.editChannel)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(action: save) {
                    if isSaving { ProgressView() } else { Text(verbatim: team.saveChanges) }
                }
                .disabled(isSaving || !changed || !valid)
                .accessibilityIdentifier("company.channel.edit.save")
            }
        }
        .onAppear(perform: fill)
        .accessibilityIdentifier("company.channel.edit")
    }

    private func fill() {
        guard !loaded, let channel = hooks.snapshot?.channel else { return }
        loaded = true
        name = channel.displayName
        purpose = channel.purpose
        header = channel.topic
    }

    private func save() {
        guard !isSaving, changed, valid else { return }
        isSaving = true
        failure = nil
        Task { @MainActor in
            let result = await hooks.store.update(companyID: hooks.companyID, channelID: hooks.channelID,
                                                  name: name, purpose: purpose, header: header)
            isSaving = false
            if case .done = result {
                dismiss()
            } else {
                failure = TeamSpaceChannelText.failure(result, team: team, copy: copy)
            }
        }
    }
}

// MARK: Channel info (the admission part)

/// Channel info's wave 1 part (Mattermost `channel_info`): the visibility line
/// and archived banner, Members / Add people / Edit, then Leave, Archive and
/// Restore. Drawn under the channel's details in its info panel.
struct TeamSpaceChannelAdmissionSection: View {
    let design: LiveDesign
    let hooks: TeamSpaceChannelHooks
    var loadMatrixThumbnail: ((String, Int) async -> Data?)? = nil

    private enum Confirm: Identifiable {
        case leave, archive, makePrivate, makePublic
        var id: Self { self }
    }

    @State private var confirm: Confirm?
    @State private var working = false
    @State private var failure: String?
    @Environment(\.colorScheme) private var scheme

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var team: TeamSpaceCopy { TeamSpaceCopy(design: design) }
    private var copy: CompanyCopy { CompanyCopy(design: design) }

    var body: some View {
        if let snapshot = hooks.snapshot {
            let abilities = hooks.store.abilities(companyID: hooks.companyID, snapshot: snapshot)
            VStack(alignment: .leading, spacing: atum.kit.space(.s3)) {
                if snapshot.channel.state == .archived {
                    Label {
                        Text(verbatim: team.archivedBanner).fixedSize(horizontal: false, vertical: true)
                    } icon: { Image(atum.symbol(.folder)) }
                        .font(.subheadline)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .padding(.horizontal, atum.kit.space(.s4))
                        .accessibilityIdentifier("info.company.archived")
                }
                card {
                    infoRow(glyph: snapshot.channel.visibility == .private ? .lock : .hash,
                            title: snapshot.channel.visibility == .private
                                ? team.detailsPrivateLine : team.detailsPublicLine,
                            trailing: nil, id: "info.company.visibility")
                    divider
                    navigationRow(glyph: .users, title: team.channelMembersMenu,
                                  trailing: snapshot.memberCount.formatted(), id: "info.company.channel.members") {
                        TeamSpaceChannelMembersView(
                            design: design, hooks: hooks, loadMatrixThumbnail: loadMatrixThumbnail)
                    }
                    if abilities.addPeople {
                        divider
                        navigationRow(glyph: .plus, title: team.addPeople, trailing: nil,
                                      id: "info.company.channel.add") {
                            TeamSpaceAddChannelPeopleView(
                                design: design, hooks: hooks, loadMatrixThumbnail: loadMatrixThumbnail)
                        }
                    }
                    if abilities.edit {
                        divider
                        navigationRow(glyph: .pencil, title: team.editChannel, trailing: nil,
                                      id: "info.company.channel.edit") {
                            TeamSpaceChannelSettingsView(design: design, hooks: hooks)
                        }
                    }
                }
                if abilities.convertToPrivate || abilities.convertToPublic {
                    // Mattermost `channel_info` "Convert to private channel"; publishing
                    // warns first that later joiners read earlier messages.
                    card {
                        if abilities.convertToPrivate {
                            actionRow(glyph: .lock, title: team.convertToPrivate, destructive: false,
                                      id: "info.company.channel.convert.private") { confirm = .makePrivate }
                        }
                        if abilities.convertToPublic {
                            actionRow(glyph: .hash, title: team.convertToPublic, destructive: false,
                                      id: "info.company.channel.convert.public") { confirm = .makePublic }
                        }
                    }
                }
                if abilities.leave || abilities.archive || abilities.restore {
                    card {
                        if abilities.restore {
                            actionRow(glyph: .history, title: team.restoreChannel, destructive: false,
                                      id: "info.company.channel.restore") { run { await $0.restore(
                                          companyID: hooks.companyID, channelID: hooks.channelID) } }
                        }
                        if abilities.leave {
                            actionRow(glyph: .logOut, title: team.leaveChannel, destructive: true,
                                      id: "info.company.channel.leave") { confirm = .leave }
                        }
                        if abilities.leave && abilities.archive { divider }
                        if abilities.archive {
                            actionRow(glyph: .folder, title: team.archiveChannel, destructive: true,
                                      id: "info.company.channel.archive") { confirm = .archive }
                        }
                    }
                }
                if let failure {
                    Text(verbatim: failure)
                        .font(.footnote)
                        .foregroundStyle(atum.color(.danger, scheme: scheme))
                        .padding(.horizontal, atum.kit.space(.s4))
                        .accessibilityIdentifier("info.company.channel.error")
                }
            }
            .confirmationDialog(confirmTitle(snapshot), isPresented: Binding(
                get: { confirm != nil }, set: { if !$0 { confirm = nil } }), titleVisibility: .visible) {
                switch confirm {
                case .leave:
                    Button(team.leaveChannelConfirm, role: .destructive) {
                        run(exits: true) { await $0.leave(companyID: hooks.companyID, channelID: hooks.channelID) }
                    }
                case .archive:
                    Button(team.archiveChannelConfirm, role: .destructive) {
                        run { await $0.archive(companyID: hooks.companyID, channelID: hooks.channelID) }
                    }
                case .makePrivate:
                    Button(team.convertToPrivateConfirm) {
                        run { await $0.setVisibility(companyID: hooks.companyID, channelID: hooks.channelID,
                                                     visibility: .private) }
                    }
                    .accessibilityIdentifier("info.company.channel.convert.private.confirm")
                case .makePublic:
                    Button(team.convertToPublicConfirm, role: .destructive) {
                        run { await $0.setVisibility(companyID: hooks.companyID, channelID: hooks.channelID,
                                                     visibility: .public) }
                    }
                    .accessibilityIdentifier("info.company.channel.convert.public.confirm")
                case nil:
                    EmptyView()
                }
                Button(design.text("src.matrix.chat-copy.copies.cancel"), role: .cancel) {}
            } message: {
                switch confirm {
                case .leave:
                    Text(verbatim: snapshot.channel.visibility == .private
                         ? team.leaveChannelPrivate : team.leaveChannelPublic)
                case .archive:
                    Text(verbatim: team.archiveChannelBody)
                case .makePrivate:
                    Text(verbatim: team.convertToPrivateBody)
                case .makePublic:
                    Text(verbatim: team.convertToPublicBody)
                case nil:
                    EmptyView()
                }
            }
            .disabled(working)
            // A fresh `GET H`: whether this install converts visibility (its header).
            .task(id: hooks.channelID) {
                await hooks.store.loadChannel(companyID: hooks.companyID, channelID: hooks.channelID)
            }
        }
    }

    private func confirmTitle(_ snapshot: CompanyAdmittedChannelSnapshot) -> String {
        switch confirm {
        case .leave: team.leaveChannelTitle(snapshot.channel.displayName)
        case .archive: team.archiveChannelTitle(snapshot.channel.displayName)
        case .makePrivate: team.convertToPrivateTitle(snapshot.channel.displayName)
        case .makePublic: team.convertToPublicTitle(snapshot.channel.displayName)
        case nil: ""
        }
    }

    private func run(exits: Bool = false,
                     _ action: @escaping (TeamSpaceChannelStore) async -> TeamSpaceChannelResult) {
        guard !working else { return }
        working = true
        failure = nil
        Task { @MainActor in
            let result = await action(hooks.store)
            working = false
            if case .done = result {
                if exits { hooks.onExit() }
            } else {
                failure = TeamSpaceChannelText.failure(result, team: team, copy: copy)
            }
        }
    }

    /// Under the row's text: the row inset, the glyph column and the gap after it.
    private var divider: some View {
        Divider().padding(.leading, atum.kit.space(.s4) + Self.glyphColumn + atum.kit.space(.s3))
    }

    private static let glyphColumn: CGFloat = 24

    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(spacing: 0) { content() }
            .background(atum.color(.cell, scheme: scheme), in: RoundedRectangle(cornerRadius: atum.kit.radius(.lg), style: .continuous))
            .padding(.horizontal, atum.kit.space(.s4))
    }

    private func rowLabel(glyph: AtumGlyph, title: String, trailing: String?, chevron: Bool) -> some View {
        HStack(spacing: atum.kit.space(.s3)) {
            Image(atum.symbol(glyph))
                .foregroundStyle(atum.color(.muted, scheme: scheme))
                .frame(width: 24)
                .accessibilityHidden(true)
            Text(verbatim: title).foregroundStyle(atum.color(.ink, scheme: scheme))
            Spacer()
            if let trailing {
                Text(verbatim: trailing).foregroundStyle(atum.color(.soft, scheme: scheme))
            }
            if chevron {
                Image(atum.symbol(.chevronRight))
                    .font(.footnote)
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, atum.kit.space(.s4))
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }

    private func infoRow(glyph: AtumGlyph, title: String, trailing: String?, id: String) -> some View {
        rowLabel(glyph: glyph, title: title, trailing: trailing, chevron: false)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(id)
    }

    private func navigationRow<Destination: View>(glyph: AtumGlyph, title: String, trailing: String?, id: String,
                                                  @ViewBuilder destination: () -> Destination) -> some View {
        NavigationLink(destination: destination) {
            rowLabel(glyph: glyph, title: title, trailing: trailing, chevron: true)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private func actionRow(glyph: AtumGlyph, title: String, destructive: Bool, id: String,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: atum.kit.space(.s3)) {
                Image(atum.symbol(glyph))
                    .frame(width: 24)
                    .accessibilityHidden(true)
                Text(verbatim: title)
                Spacer()
                if working { ProgressView().controlSize(.small) }
            }
            .foregroundStyle(atum.color(destructive ? .danger : .ink, scheme: scheme))
            .padding(.horizontal, atum.kit.space(.s4))
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}
