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
        /// The company-sheet tab the row's chevron opens: the first one this
        /// member may open on the phone (`AccountTeamSpaceSummary.make`). Nil
        /// draws no chevron, so there is never a dead settings affordance.
        let settingsTab: CompanySettingsSection?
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
    /// The Personal row's chevron: the switcher closes first, then Settings
    /// opens (`Router.presentSettings` waits for this sheet's `onDismiss`).
    let openSettings: () -> Void
    /// A Team Space row's chevron: the scope moves to that company, the
    /// switcher closes, then its company sheet opens on the tab
    /// (`Router.openTeamSpaceSettingsFromSwitcher`).
    let openCompanySettings: (String, CompanySettingsSection) -> Void
    let acceptInvitation: (String) async -> Bool
    let declineInvitation: (String) -> Void
    let createCompany: (String) async -> CompanyCreateFailure?
    let createNameEdited: () -> Void
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?
}

/// REQ-SPACE-SWITCHER-ENTITY-UX-01 (owner, 14 Dec 2026): a list of entities
/// to pick from. Personal and every confirmed company share one row anatomy:
/// face, name and short metadata, unread mark, and a trailing chevron that
/// opens that entity's own settings. The row itself switches space and
/// closes the sheet; the active entity is highlighted (a selected fill and a
/// ring around its face, plus the `isSelected` trait), never a checkmark.
/// "Create new team" closes the Team Spaces list as a quiet secondary row;
/// invitations waiting follow it.
struct SpaceSwitcherSheet: View {
    let design: LiveDesign
    let presentation: SpaceSwitcherPresentation
    let actions: SpaceSwitcherActions

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var art: AtumAvatarArt?
    @State private var joiningID: String?
    @State private var joinFailures = 0

    /// Every entity's face, and the ring that marks the active one around it.
    private static let faceSize: CGFloat = 40
    private static let ringSize: CGFloat = 48
    /// The chevron's visible disc inside its 44 pt hit target.
    private static let chevronDisc: CGFloat = 30
    private static let hitTarget: CGFloat = 44

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }
    private var companyCopy: CompanyCopy { CompanyCopy(design: design) }
    private var personalWord: String { design.text("shared.matrix-company-copy.copy.personal") }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    personalRow
                }
                if !presentation.companies.isEmpty || presentation.canCreate {
                    Section {
                        ForEach(presentation.companies) { company in
                            companyRow(company)
                        }
                        if presentation.canCreate {
                            createRow
                        }
                    } header: {
                        Text(verbatim: RedesignCopy.text(.spaceTeamSpacesHeading, design: design))
                            .accessibilityIdentifier("space.switcher.companies")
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
            let side = AtumAvatar.thumbnailPixelSide(for: Self.faceSize)
            guard let data = await load(uri, side), !Task.isCancelled else { return }
            art = await AtumAvatarArt.load(data: data, pixelSide: side)
        }
    }

    // MARK: Entities

    /// Personal: the account's own face and name, "@handle · Personal", and
    /// its chevron to the account's Settings.
    private var personalRow: some View {
        let active = presentation.scope.isPersonal
        let handle = presentation.handle.flatMap { $0.isEmpty ? nil : "@" + $0 }
        let metadata = [handle, personalWord].compactMap { $0 }.joined(separator: " · ")
        return entityRow(
            active: active,
            unread: false,
            select: {
                actions.selectPersonal()
                dismiss()
            },
            selectLabel: [presentation.accountName, metadata].joined(separator: ", "),
            selectIdentifier: "space.switcher.personal",
            settings: SettingsChevron(label: RedesignCopy.text(.spaceRowOpenSettingsLabel, design: design),
                                      identifier: "space.switcher.settings",
                                      open: actions.openSettings)
        ) {
            AtumAvatar(kind: .person, name: presentation.accountName, art: art, size: Self.faceSize)
        } title: {
            presentation.accountName
        } metadata: {
            Text(verbatim: metadata)
                .lineLimit(1)
        } trailing: {
            EmptyView()
        }
    }

    private func companyRow(_ company: SpaceSwitcherPresentation.Company) -> some View {
        entityRow(
            active: company.isActive,
            unread: company.badge != .none,
            select: {
                actions.selectCompany(company.id)
                dismiss()
            },
            selectLabel: ([company.title] + [company.role].compactMap { $0 }
                          + companyCopy.markDescription(company.badge)).joined(separator: ", "),
            selectIdentifier: "space.switcher.company." + company.id,
            settings: company.settingsTab.map { tab in
                SettingsChevron(label: RedesignCopy.text(.spaceCompanyOpenSettingsLabel, design: design,
                                                         values: ["company": company.title]),
                                identifier: "space.switcher.companySettings." + company.id,
                                open: { actions.openCompanySettings(company.id, tab) })
            }
        ) {
            CompanyLogo(name: company.title, logoURI: company.logoURI, size: Self.faceSize,
                        loadMatrixThumbnail: actions.loadMatrixThumbnail)
        } title: {
            company.title
        } metadata: {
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

    /// The quiet last row of Team Spaces: a muted plus in the faces' column
    /// and "Create new team", pushing the create form.
    private var createRow: some View {
        NavigationLink {
            CompanyCreateForm(design: design, canCreate: presentation.canCreate,
                              create: actions.createCompany,
                              nameEdited: actions.createNameEdited,
                              onCreated: { dismiss() })
        } label: {
            HStack(spacing: kit.space(.s3)) {
                Image(atum.symbol(.plus))
                    .font(.body.weight(.medium))
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .frame(width: Self.faceSize, height: Self.faceSize)
                    .background(Circle().fill(atum.kitColor(.fillQuiet, scheme: scheme)))
                    .frame(width: Self.ringSize, height: Self.ringSize)
                    .accessibilityHidden(true)
                Text(verbatim: RedesignCopy.text(.spaceCreateNewTeam, design: design))
                    .font(.body)
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
            }
            .frame(minHeight: Self.hitTarget)
        }
        .listRowBackground(rowBackground(active: false))
        .accessibilityIdentifier("space.switcher.create")
    }

    // MARK: Row anatomy

    private struct SettingsChevron {
        let label: String
        let identifier: String
        let open: () -> Void
    }

    /// One entity: the row button (face, name, metadata, unread mark) picks
    /// the space; the separate trailing chevron button opens its settings.
    /// Two sibling buttons, never nested, so a chevron tap never switches.
    private func entityRow<Face: View, Metadata: View, Trailing: View>(
        active: Bool,
        unread: Bool,
        select: @escaping () -> Void,
        selectLabel: String,
        selectIdentifier: String,
        settings: SettingsChevron?,
        @ViewBuilder face: () -> Face,
        title: () -> String,
        @ViewBuilder metadata: () -> Metadata,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: kit.space(.s1)) {
            Button(action: select) {
                HStack(spacing: kit.space(.s3)) {
                    face()
                        .frame(width: Self.ringSize, height: Self.ringSize)
                        .overlay {
                            Circle()
                                .strokeBorder(atum.color(.ink, scheme: scheme),
                                              lineWidth: contrast == .increased ? 2.5 : 2)
                                .opacity(active ? 1 : 0)
                        }
                    VStack(alignment: .leading, spacing: kit.space(.s1)) {
                        Text(verbatim: title())
                            .font(.body.weight(active || unread ? .semibold : .regular))
                            .foregroundStyle(atum.color(.ink, scheme: scheme))
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                        metadata()
                            .font(.footnote)
                            .foregroundStyle(atum.color(.muted, scheme: scheme))
                    }
                    Spacer(minLength: kit.space(.s2))
                    trailing()
                }
                .frame(minHeight: 56)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: selectLabel))
            .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
            .accessibilityIdentifier(selectIdentifier)
            if let settings {
                Button(action: settings.open) {
                    Image(atum.symbol(.chevronRight))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(atum.color(active ? .ink : .muted, scheme: scheme))
                        .frame(width: Self.chevronDisc, height: Self.chevronDisc)
                        .background(Circle().fill(atum.kitColor(active ? .fillHover : .fillQuiet, scheme: scheme)))
                        .frame(width: Self.hitTarget, height: Self.hitTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text(verbatim: settings.label))
                .accessibilityIdentifier(settings.identifier)
            } else {
                Color.clear
                    .frame(width: Self.hitTarget, height: Self.hitTarget)
                    .accessibilityHidden(true)
            }
        }
        .listRowBackground(rowBackground(active: active))
    }

    /// The cell surface; the active entity's row carries the selected fill
    /// over it in both appearances.
    private func rowBackground(active: Bool) -> some View {
        ZStack {
            atum.color(.cell, scheme: scheme)
            if active {
                atum.kitColor(.fillSelected, scheme: scheme)
            }
        }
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
