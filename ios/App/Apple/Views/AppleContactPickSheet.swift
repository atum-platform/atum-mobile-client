import AtumChat
import ContactsUI
import Foundation
import SwiftUI

/// REQ-APPLE-INTEGRATIONS-01 Wave 3 (S4u, P1-5 / OD-4): the local picker for
/// an ambiguous Contacts match. The matches never leave this iPhone; the
/// person picks one person and one phone number or email, and only that
/// value is sent (`.picked`). "None of these" and a swipe down answer
/// `.dismissed`, which the engine reports as cancelled.
///
/// Labels ("mobile", "work", …) arrive already system-localized
/// (`CNLabeledValue.localizedString(forLabel:)`, in the service), so there
/// are no label strings here. Under iOS limited access the system
/// `ContactAccessButton` adds people to the shared set with its own words.
struct AppleContactPickSheet: View {
    let design: LiveDesign
    let query: String
    let candidates: [AppleContactCandidate]
    /// iOS granted limited Contacts access only.
    let isLimited: Bool
    let pick: @MainActor (_ contactID: String, _ valueID: String) -> Void
    let noneOfThese: @MainActor () -> Void
    var onApproveContacts: @MainActor ([String]) -> Void = { _ in }

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(AppleSourcesText.text(design, .pickerBody))
                        .font(.footnote)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                        .listRowBackground(Color.clear)
                        .accessibilityIdentifier("apple.picker.body")
                }
                ForEach(AppleContactPickRows.displayCandidates(candidates)) { candidate in
                    Section {
                        group(candidate, values: candidate.phones, caption: .pickerChooseNumber)
                        group(candidate, values: candidate.emails, caption: .pickerChooseEmail)
                    } header: {
                        header(candidate)
                    }
                }
                Section {
                    Button(AppleSourcesText.text(design, .pickerNoneOfThese), action: noneOfThese)
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .accessibilityIdentifier("apple.picker.none")
                } footer: {
                    if isLimited {
                        VStack(alignment: .leading, spacing: kit.space(.s2)) {
                            Text(AppleSourcesText.text(design, .pickerLimitedFooter))
                                .fixedSize(horizontal: false, vertical: true)
                            ContactAccessButton(queryString: query) { ids in
                                onApproveContacts(ids)
                            }
                            .accessibilityIdentifier("apple.picker.add-contacts")
                        }
                        .accessibilityIdentifier("apple.picker.limited")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(atum.color(.ground, scheme: scheme))
            .navigationTitle(AppleSourcesText.text(design, .pickerTitle))
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(atum.color(.ground, scheme: scheme))
        .accessibilityIdentifier("apple.picker.sheet")
    }

    @ViewBuilder
    private func group(_ candidate: AppleContactCandidate, values: [AppleContactValue],
                       caption: AppleSourcesPendingCopy.Key) -> some View {
        if !values.isEmpty {
            if AppleContactPickRows.showsCaptions(candidate) {
                Text(AppleSourcesText.text(design, caption))
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .accessibilityAddTraits(.isHeader)
            }
            ForEach(values) { value in
                Button {
                    pick(candidate.id, value.id)
                } label: {
                    VStack(alignment: .leading, spacing: kit.space(.s1)) {
                        if !value.label.isEmpty {
                            Text(verbatim: value.label)
                                .font(.footnote)
                                .foregroundStyle(atum.color(.soft, scheme: scheme))
                        }
                        Text(verbatim: value.value)
                            .font(.body)
                            .foregroundStyle(atum.color(.ink, scheme: scheme))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("apple.picker.value.\(value.id)")
            }
        }
    }

    private func header(_ candidate: AppleContactCandidate) -> some View {
        let names = AppleContactPickRows.names(candidate, locale: Locale(identifier: design.locale))
        return VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: names.primary)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(atum.color(.ink, scheme: scheme))
            if let secondary = names.secondary {
                Text(verbatim: secondary)
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
            }
        }
        .textCase(nil)
        .accessibilityElement(children: .combine)
    }
}

/// How a candidate reads in the picker.
enum AppleContactPickRows {
    /// The person's name in the locale's order, with the organization under
    /// it; an organization-only contact shows the organization alone.
    static func names(_ candidate: AppleContactCandidate, locale: Locale) -> (primary: String, secondary: String?) {
        var components = PersonNameComponents()
        components.givenName = candidate.givenName.isEmpty ? nil : candidate.givenName
        components.familyName = candidate.familyName.isEmpty ? nil : candidate.familyName
        let name = components.formatted(.name(style: .medium).locale(locale))
            .trimmingCharacters(in: .whitespaces)
        let organization = candidate.organization.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { return (organization, nil) }
        return (name, organization.isEmpty ? nil : organization)
    }

    /// "Choose a phone number" / "Choose an email" only when a contact offers both kinds.
    static func showsCaptions(_ candidate: AppleContactCandidate) -> Bool {
        !candidate.phones.isEmpty && !candidate.emails.isEmpty
    }

    /// Filters out candidates that have neither phone numbers nor email
    /// addresses so the picker never renders empty section headers.
    static func displayCandidates(_ candidates: [AppleContactCandidate]) -> [AppleContactCandidate] {
        candidates.filter { !$0.values.isEmpty }
    }
}
