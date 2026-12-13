import AtumChat
import AtumDesign
import AtumNativeAPI
import SwiftUI

// RD-5 (plan A8/A9): the avatar's space switch. The shell owns the scope
// (`Router.spaceScope`) and presents this sheet from its root, beside
// Settings (`Router.presentSpaceSwitcher`); the root headers' leading face
// reads `SpaceSwitchContext` from the environment to open it. With space
// switching off, or for an account with nothing to switch to, no context is
// set and every face keeps today's behaviour.

/// What a root header's leading face needs to open the space switcher.
struct SpaceSwitchContext {
    let scope: SpaceScope
    let accountName: String
    let accountAvatarURL: String?
    /// A confirmed active member of at least one company: the face wears the
    /// switch mark. Invitation-only and creation-only accounts reach their
    /// invitations and "Create company" from the same face, unmarked.
    let showsSwitchMark: Bool
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?
    let open: @MainActor () -> Void
}

extension EnvironmentValues {
    /// Set by the shell only while avatar space switching is available and
    /// there is something to switch to; nil keeps today's faces.
    @Entry var spaceSwitch: SpaceSwitchContext?
}

/// The small switch mark on a face (two stacked chevrons on a ground disc):
/// this face switches space.
struct SpaceSwitchMark: View {
    let design: LiveDesign

    @Environment(\.colorScheme) private var scheme

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        Image(atum.symbol(.chevronUpDown))
            .font(.caption2.weight(.bold))
            .dynamicTypeSize(...DynamicTypeSize.large)
            .foregroundStyle(atum.color(.ink, scheme: scheme))
            .frame(width: 18, height: 18)
            .background(Circle().fill(atum.color(.ground, scheme: scheme)))
            .overlay(Circle().stroke(atum.kitColor(.line, scheme: scheme), lineWidth: 1))
            .accessibilityHidden(true)
    }
}

/// The person's face as a root header's leading control (Drive, Discover):
/// it opens the space switcher. Chats keeps `HomeAccountFace`, which reads
/// the same context; Team Space draws the company's tile instead
/// (`SpaceSwitchCompanyFace`).
struct SpaceSwitchPersonFace: View {
    let design: LiveDesign
    let context: SpaceSwitchContext
    let identifier: String

    @State private var art: AtumAvatarArt?

    var body: some View {
        Button { context.open() } label: {
            AtumAvatar(kind: .person, name: context.accountName, art: art, size: HomeAccountFace.size)
                .overlay(alignment: .bottomTrailing) {
                    if context.showsSwitchMark { SpaceSwitchMark(design: design).offset(x: 3, y: 3) }
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(verbatim: RedesignCopy.text(.spaceAvatarSwitchLabel, design: design,
                                                             values: ["name": context.accountName])))
        .accessibilityValue(Text(verbatim: design.text("shared.matrix-company-copy.copy.personal")))
        .accessibilityIdentifier(identifier)
        .task(id: context.accountAvatarURL) {
            art = nil
            guard let uri = context.accountAvatarURL, let load = context.loadMatrixThumbnail else { return }
            let side = AtumAvatar.thumbnailPixelSide(for: HomeAccountFace.size)
            guard let data = await load(uri, side), !Task.isCancelled else { return }
            art = await AtumAvatarArt.load(data: data, pixelSide: side)
        }
    }
}

/// Team Space's leading control in a company space: the company's square
/// tile with the switch mark, from the same corner as the personal face, so
/// Personal is one tap away.
struct SpaceSwitchCompanyFace: View {
    let design: LiveDesign
    let context: SpaceSwitchContext
    let companyName: String
    let logoURI: String?

    var body: some View {
        Button { context.open() } label: {
            CompanyLogo(name: companyName, logoURI: logoURI, size: HomeAccountFace.size,
                        loadMatrixThumbnail: context.loadMatrixThumbnail)
                .overlay(alignment: .bottomTrailing) {
                    SpaceSwitchMark(design: design).offset(x: 3, y: 3)
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(verbatim: RedesignCopy.text(.spaceAvatarSwitchLabel, design: design,
                                                             values: ["name": context.accountName])))
        .accessibilityValue(Text(verbatim: companyName))
        .accessibilityIdentifier("space.switch.face.company")
    }
}

// MARK: - The sheet

struct SpaceSwitcherPresentation {
    struct Company: Identifiable, Equatable {
        let id: String
        let title: String
        let logoURI: String?
        /// The viewer's confirmed role in words (Admin / Member), when known.
        let role: String?
        let badge: Badge
        let isActive: Bool
    }

    let scope: SpaceScope
    let accountName: String
    let accountAvatarURL: String?
    /// The owner's own verified @handle, when the directory has one.
    let handle: String?
    /// Only companies whose membership is confirmed active, in the
    /// workspace's order (`CompanyWorkspaceModel.confirmedCompanyIDs`).
    let companies: [Company]
    let invitations: [CompanyHomeRow]
    let canCreate: Bool
}

struct SpaceSwitcherActions {
    let selectPersonal: () -> Void
    let selectCompany: (String) -> Void
    /// Settings: the switcher closes first, then Settings opens
    /// (`Router.presentSettings` waits for this sheet's `onDismiss`).
    let openSettings: () -> Void
    let acceptInvitation: (String) async -> Bool
    let declineInvitation: (String) -> Void
    let createCompany: (String) async -> CompanyCreateFailure?
    let createNameEdited: () -> Void
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?
}

/// Personal, each confirmed company, the invitations waiting, Create
/// company and Settings. Picking a space switches the root bar's scope and
/// closes the sheet.
struct SpaceSwitcherSheet: View {
    let design: LiveDesign
    let presentation: SpaceSwitcherPresentation
    let actions: SpaceSwitcherActions

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var art: AtumAvatarArt?
    @State private var joiningID: String?
    @State private var joinFailures = 0

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }
    private var companyCopy: CompanyCopy { CompanyCopy(design: design) }

    var body: some View {
        NavigationStack {
            List {
                accountSection
                Section {
                    personalRow
                }
                if !presentation.companies.isEmpty {
                    Section {
                        ForEach(presentation.companies) { company in
                            companyRow(company)
                        }
                    } header: {
                        Text(verbatim: RedesignCopy.text(.spaceTeamSpacesHeading, design: design))
                            .accessibilityIdentifier("space.switcher.companies")
                    } footer: {
                        Text(verbatim: RedesignCopy.text(.spaceConfirmedCompaniesFootnote, design: design))
                    }
                }
                if !presentation.invitations.isEmpty {
                    Section {
                        ForEach(presentation.invitations) { row in
                            CompanyInvitationCard(design: design, row: row, joiningID: joiningID,
                                                  join: { join(row) },
                                                  later: { actions.declineInvitation(row.invitationID) })
                                .listRowInsets(EdgeInsets(top: kit.space(.s2), leading: kit.space(.s4),
                                                          bottom: kit.space(.s2), trailing: kit.space(.s4)))
                                .listRowBackground(Color.clear)
                        }
                    } header: {
                        Text(verbatim: companyCopy.invitationsTitle)
                            .accessibilityIdentifier("space.switcher.invitations")
                    }
                }
                if presentation.canCreate {
                    Section {
                        NavigationLink {
                            CompanyCreateForm(design: design, canCreate: presentation.canCreate,
                                              create: actions.createCompany,
                                              nameEdited: actions.createNameEdited,
                                              onCreated: { dismiss() })
                        } label: {
                            Label {
                                Text(verbatim: design.text("shared.matrix-company-copy.copy.createCompany"))
                                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                            } icon: {
                                Image(atum.symbol(.plus))
                                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                            }
                            .frame(minHeight: 44)
                        }
                        .accessibilityIdentifier("space.switcher.create")
                    }
                }
            }
            .phoneScreenName(RedesignCopy.text(.spaceSwitcherTitle, design: design))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { atum.barIcon(.close) }
                        .accessibilityLabel(design.text("desktop.common.close"))
                        .accessibilityIdentifier("space.switcher.close")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .sensoryFeedback(.error, trigger: joinFailures)
        .accessibilityIdentifier("space.switcher.sheet")
        .task(id: presentation.accountAvatarURL) {
            art = nil
            guard let uri = presentation.accountAvatarURL, let load = actions.loadMatrixThumbnail else { return }
            let side = AtumAvatar.thumbnailPixelSide(for: HomeAccountFace.size)
            guard let data = await load(uri, side), !Task.isCancelled else { return }
            art = await AtumAvatarArt.load(data: data, pixelSide: side)
        }
    }

    // MARK: Account and Settings

    /// The account card (face, name, verified handle) and Settings under it.
    /// Inside a company the row says "Atum Settings", so global Settings is
    /// never mistaken for the company's own settings.
    private var accountSection: some View {
        Section {
            HStack(spacing: kit.space(.s3)) {
                AtumAvatar(kind: .person, name: presentation.accountName, art: art, size: HomeAccountFace.size)
                VStack(alignment: .leading, spacing: kit.space(.s1)) {
                    Text(verbatim: presentation.accountName)
                        .font(.headline)
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                    if let handle = presentation.handle, !handle.isEmpty {
                        Text(verbatim: "@" + handle)
                            .font(.subheadline)
                            .foregroundStyle(atum.color(.muted, scheme: scheme))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, kit.space(.s1))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("space.switcher.account")
            Button {
                actions.openSettings()
            } label: {
                HStack(spacing: kit.space(.s3)) {
                    Image(atum.symbol(.settings))
                        .font(.body)
                        .frame(width: 36)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: kit.space(.s1) / 2) { // design-lint: allow: subtitle hairline gap
                        Text(verbatim: settingsTitle)
                            .font(.body)
                        Text(verbatim: RedesignCopy.text(.spaceSettingsRowSubtitle, design: design))
                            .font(.footnote)
                            .foregroundStyle(atum.color(.muted, scheme: scheme))
                    }
                    Spacer(minLength: kit.space(.s2))
                    Image(atum.symbol(.chevronRight))
                        .font(.caption)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("space.switcher.settings")
        }
    }

    private var settingsTitle: String {
        presentation.scope.isCompany
            ? RedesignCopy.text(.spaceAppSettingsRowTitle, design: design)
            : design.text("desktop.atum.settings.title")
    }

    // MARK: Spaces

    private var personalRow: some View {
        let active = presentation.scope.isPersonal
        return Button {
            actions.selectPersonal()
            dismiss()
        } label: {
            spaceRow(active: active) {
                AtumAvatar(kind: .person, name: presentation.accountName, art: art, size: 36)
            } title: {
                Text(verbatim: design.text("shared.matrix-company-copy.copy.personal"))
                    .font(.body.weight(.semibold))
            } subtitle: {
                // Work is not live on the phone yet, so the subtitle never names it.
                Text(verbatim: RedesignCopy.text(.spacePersonalSubtitle, design: design))
            } trailing: {
                EmptyView()
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("space.switcher.personal")
    }

    private func companyRow(_ company: SpaceSwitcherPresentation.Company) -> some View {
        Button {
            actions.selectCompany(company.id)
            dismiss()
        } label: {
            spaceRow(active: company.isActive) {
                CompanyLogo(name: company.title, logoURI: company.logoURI, size: 36,
                            loadMatrixThumbnail: actions.loadMatrixThumbnail)
            } title: {
                Text(verbatim: company.title)
                    .font(.body.weight(company.badge == .none ? .regular : .semibold))
            } subtitle: {
                if let role = company.role {
                    Text(verbatim: role)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, kit.space(.s2))
                        .padding(.vertical, kit.space(.s1) / 2) // design-lint: allow: pill's hairline inset
                        .background(Capsule().fill(atum.kitColor(.fillQuiet, scheme: scheme)))
                }
            } trailing: {
                HomeBadgeView(design: design, badge: company.badge, pinned: false)
                    .accessibilityIdentifier("space.switcher.badge." + company.id)
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: ([company.title] + [company.role].compactMap { $0 }
                                            + companyCopy.markDescription(company.badge)).joined(separator: ", ")))
        .accessibilityAddTraits(company.isActive ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("space.switcher.company." + company.id)
    }

    private func spaceRow<Face: View, Title: View, Subtitle: View, Trailing: View>(
        active: Bool,
        @ViewBuilder face: () -> Face,
        @ViewBuilder title: () -> Title,
        @ViewBuilder subtitle: () -> Subtitle,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: kit.space(.s3)) {
            face()
            VStack(alignment: .leading, spacing: kit.space(.s1)) {
                title()
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                subtitle()
                    .font(.footnote)
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
            }
            Spacer(minLength: kit.space(.s2))
            trailing()
            Image(atum.symbol(.check))
                .font(.body.weight(.semibold))
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .opacity(active ? 1 : 0)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }

    private func join(_ row: CompanyHomeRow) {
        guard joiningID == nil else { return }
        joiningID = row.id
        Task { @MainActor in
            let accepted = await actions.acceptInvitation(row.invitationID)
            joiningID = nil
            if accepted { dismiss() } else { joinFailures &+= 1 }
        }
    }
}
