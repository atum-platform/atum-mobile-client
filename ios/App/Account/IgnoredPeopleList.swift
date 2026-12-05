import AtumChat
import SwiftUI

/// One person on the Matrix ignore list (`m.ignored_user_list`).
struct IgnoredPerson: Identifiable, Equatable, Sendable {
    let userID: String
    let name: String?
    var id: String { userID }

    /// Their profile name; else the readable part of their address; else the
    /// word for someone unnamed. Never an opaque allocated ID (desktop
    /// `person-name.ts`, ledger AC8).
    /// A readable early localpart reads as a name, without an "@": it is not
    /// a handle, and the directory may give that handle to someone else.
    func shownName(unnamed: String) -> String {
        MatrixPersonName.shown(name, userID: userID, unnamed: unnamed)
    }
}

/// Settings › Account › Privacy › "Người đã ẩn": everyone this account
/// ignores, each with "Bỏ ẩn" (the desktop's moderation words). A failed read
/// says so with Try again, never "No one is blocked"; a failed unignore keeps
/// the row and says it went wrong (desktop `ignored-people.tsx`).
struct IgnoredPeopleList: View {
    let design: LiveDesign
    let actions: AccountActions

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var controller = IgnoredPeopleController()

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        List {
            Section {
                rows
            } footer: {
                Text(design.text("src.matrix.moderation-copy.copies.ignoredHelp"))
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(atum.color(.ground, scheme: scheme).ignoresSafeArea())
        .phoneScreenName(design.text("src.matrix.moderation-copy.copies.ignoredPeople"))
        .task { await controller.load(using: actions.ignoredPeople) }
        .accessibilityIdentifier("account.ignored")
    }

    @ViewBuilder private var rows: some View {
        switch controller.loadState {
        case .loading:
            AtomWait().frame(width: 20, height: 20)
                .frame(maxWidth: .infinity, minHeight: 44)
                .accessibilityIdentifier("account.ignored.loading")
        case .failed:
            // Same row as Settings' devices that failed to load
            // (`AccountSettingsDetail`), stacked at accessibility sizes.
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: kit.space(.s2)))
                : AnyLayout(HStackLayout(spacing: kit.space(.s3)))
            layout {
                Text(design.text("src.matrix.security-copy.copies.error"))
                    .font(.body)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("account.ignored.failed")
                Button(design.text("src.matrix.security-copy.copies.retry")) {
                    Task { await controller.load(using: actions.ignoredPeople) }
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .tint(atum.color(.ink, scheme: scheme))
                .accessibilityIdentifier("account.ignored.retry")
            }
            .padding(.vertical, kit.space(.s2))
            .frame(minHeight: 52)
        case let .loaded(people) where people.isEmpty:
            Text(design.text("src.matrix.moderation-copy.copies.empty"))
                .foregroundStyle(atum.kitColor(.ink3, scheme: scheme))
                .frame(minHeight: 44)
                .accessibilityIdentifier("account.ignored.empty")
        case let .loaded(people):
            ForEach(people) { person in
                personRow(person)
            }
            if controller.unignoreFailed {
                Text(design.text("src.matrix.conversation-copy.copies.error"))
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("account.ignored.unignore.error")
            }
        }
    }

    private func personRow(_ person: IgnoredPerson) -> some View {
        let name = person.shownName(
            unnamed: design.text("src.matrix.conversation-copy.copies.unnamed"))
        return HStack(spacing: kit.space(.s3)) {
            AtumAvatar(kind: .person, name: name, size: 32)
            Text(verbatim: name)
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .lineLimit(1)
            Spacer(minLength: 8)
            Button(design.text("src.matrix.moderation-copy.copies.unignore")) {
                Task { await controller.unignore(person, using: actions.setIgnored) }
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .tint(atum.color(.ink, scheme: scheme))
            // One unignore at a time: every row waits while any is in flight.
            .disabled(controller.workingUserID != nil)
            .accessibilityIdentifier("account.ignored.unignore." + person.userID)
        }
        .frame(minHeight: 52)
    }
}
