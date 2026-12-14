import AtumChat
import AtumNativeAPI
import Contacts
import ContactsUI
import SwiftUI
import UIKit

// REQ-CONTACTS-AUTO-SIGNUP-01 M2 (OD-4, after W5): one person from the
// device's contacts, through the system picker.
//
// `CNContactPickerViewController` runs out of process: the app never holds
// Contacts permission, never shows a Contacts prompt and needs no
// `NSContactsUsageDescription` for it. Only the one email the person chooses
// comes back (`displayedPropertyKeys` is emails only). Nothing from the
// address book is enumerated, kept or uploaded; the email goes to the
// existing exact lookup and nowhere else (plan §5.1 step 1, §10.2 P1).

/// Presents the system contact picker while `isPresented` is true and hands
/// back exactly one `ContactsDiscoveryPicker.Pick`. Attach with `.background`.
struct SingleContactPicker: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let onPick: @MainActor (ContactsDiscoveryPicker.Pick) -> Void

    /// The picker exists on every iPhone; kept as a seam so a host without it
    /// shows the locked fallback (`pickerUnavailableFallback`).
    static var isAvailable: Bool { NSClassFromString("CNContactPickerViewController") != nil }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIViewController(context: Context) -> UIViewController {
        let host = UIViewController()
        host.view.isHidden = true
        host.view.isUserInteractionEnabled = false
        return host
    }

    func updateUIViewController(_ host: UIViewController, context: Context) {
        guard isPresented, host.presentedViewController == nil, !context.coordinator.isPresenting else { return }
        // Keep the callback from the account that presented this picker.
        // A SwiftUI update during selection must never redirect the result.
        context.coordinator.parent = self
        let picker = CNContactPickerViewController()
        picker.delegate = context.coordinator
        picker.displayedPropertyKeys = [CNContactEmailAddressesKey]
        // A contact with at most one email returns directly (the app reads its
        // one email or says it has none); with several, the card opens and the
        // person taps the one email to use. Only an email can be chosen.
        picker.predicateForSelectionOfContact = NSPredicate(format: "emailAddresses.@count <= 1")
        picker.predicateForSelectionOfProperty = NSPredicate(format: "key == %@", CNContactEmailAddressesKey)
        let coordinator = context.coordinator
        coordinator.isPresenting = true
        // After this update pass, so SwiftUI is not mid-transaction.
        Task { @MainActor in
            guard coordinator.parent.isPresented, host.view.window != nil, host.presentedViewController == nil else {
                coordinator.finish(nil)
                return
            }
            host.present(picker, animated: true)
        }
    }

    @MainActor
    final class Coordinator: NSObject, CNContactPickerDelegate {
        var parent: SingleContactPicker
        var isPresenting = false

        init(parent: SingleContactPicker) { self.parent = parent }

        func finish(_ pick: ContactsDiscoveryPicker.Pick?) {
            guard isPresenting else { return }
            isPresenting = false
            guard parent.isPresented else { return }
            parent.isPresented = false
            if let pick { parent.onPick(pick) }
        }

        nonisolated func contactPickerDidCancel(_ picker: CNContactPickerViewController) {
            MainActor.assumeIsolated { finish(nil) }
        }

        nonisolated func contactPicker(_ picker: CNContactPickerViewController, didSelect contact: CNContact) {
            // Only the emails of the one chosen person; nothing else is read.
            let emails = contact.isKeyAvailable(CNContactEmailAddressesKey)
                ? contact.emailAddresses.map { $0.value as String } : []
            MainActor.assumeIsolated { finish(ContactsDiscoveryPicker.pick(contactEmails: emails)) }
        }

        nonisolated func contactPicker(_ picker: CNContactPickerViewController,
                                       didSelect contactProperty: CNContactProperty) {
            let email = contactProperty.key == CNContactEmailAddressesKey ? contactProperty.value as? String : nil
            MainActor.assumeIsolated {
                finish(email.map(ContactsDiscoveryPicker.pick(selectedEmail:)) ?? .noEmail)
            }
        }
    }
}

/// "Pick from device contacts" in Add contact: the locked disclosure, the
/// system picker, then the existing exact lookup with neutral results.
/// A hit opens the person's card to save; the card offers Message as usual.
struct SingleContactPickerSection: View {
    let design: LiveDesign
    let actions: PersonalContactsActions
    let open: (PersonalContactCardRequest) -> Void

    @State private var showsDisclosure = false
    @State private var showsPicker = false
    @State private var phase: ContactsDiscoveryPicker.LookupPhase?
    @State private var hits = [HomeGroupCandidate]()
    @State private var lookup: Task<Void, Never>?
    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        Section {
            if SingleContactPicker.isAvailable {
                Button {
                    phase = nil
                    hits = []
                    showsDisclosure = true
                } label: {
                    Label(text(.pickerEntryAction), image: atum.symbol(.users))
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .frame(minHeight: 44, alignment: .leading)
                }
                .disabled(phase == .searching)
                .accessibilityIdentifier("contacts.picker.entry")
            }
            if let phase { phaseRows(phase) }
        }
        .listRowBackground(atum.color(.cell, scheme: scheme))
        .background(SingleContactPicker(isPresented: $showsPicker) { pick in handle(pick) })
        .alert(text(.pickerDisclosureTitle), isPresented: $showsDisclosure) {
            Button(text(.pickerDisclosureContinueAction)) { showsPicker = true }
                .accessibilityIdentifier("contacts.picker.continue")
            Button(PersonalContactsCopy.text(.cancelAction, design: design), role: .cancel) {}
        } message: {
            Text(verbatim: text(.pickerDisclosureBody))
        }
        .onAppear {
            if !SingleContactPicker.isAvailable { phase = .pickerUnavailable }
        }
        .onChange(of: actions.accountGeneration) { _, _ in reset() }
        .onDisappear { lookup?.cancel() }
    }

    @ViewBuilder private func phaseRows(_ phase: ContactsDiscoveryPicker.LookupPhase) -> some View {
        let words = ContactsDiscoveryPicker.copy(for: phase)
        if phase == .searching {
            HStack(spacing: atum.kit.space(.s2)) {
                ProgressView()
                if let body = words.body {
                    Text(verbatim: text(body)).foregroundStyle(atum.color(.muted, scheme: scheme))
                }
            }
            .frame(minHeight: 44)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("contacts.picker.searching")
        } else {
            if words.title != nil || words.body != nil {
                VStack(alignment: .leading, spacing: atum.kit.space(.s1)) {
                    if let title = words.title {
                        Text(verbatim: text(title))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(atum.color(.ink, scheme: scheme))
                            .accessibilityAddTraits(.isHeader)
                    }
                    if let body = words.body {
                        Text(verbatim: text(body))
                            .font(.footnote)
                            .foregroundStyle(atum.color(.soft, scheme: scheme))
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("contacts.picker.result.\(String(describing: phase))")
            }
            if phase == .hit {
                ForEach(hits) { person in
                    Button {
                        open(PersonalContactCardRequest(subject: person.id, profile: person, fromSearch: true))
                    } label: {
                        HStack(spacing: atum.kit.space(.s2)) {
                            HomeDiscoveryPersonRow(design: design, person: person,
                                                   load: actions.loadMatrixThumbnail, handles: actions.handles)
                            Spacer(minLength: 0)
                            Text(verbatim: text(.pickerHitSaveAction))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(atum.color(.ink, scheme: scheme))
                        }
                        .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(Text(verbatim: text(.pickerHitSaveAction)))
                    .accessibilityIdentifier("contacts.picker.hit")
                }
            }
        }
    }

    private func handle(_ pick: ContactsDiscoveryPicker.Pick) {
        guard actions.isCurrent() else { return }
        lookup?.cancel()
        hits = []
        switch pick {
        case .noEmail:
            phase = .noEmail
        case .ambiguous:
            phase = nil
        case let .email(email):
            // General people search falls back to the directory for non-emails.
            guard NativeEmailAddress.normalized(email) == email else { phase = .noEmail; return }
            phase = .searching
            lookup = Task { @MainActor in
                guard !Task.isCancelled, actions.isCurrent() else { return }
                let found = await actions.search(email)
                guard !Task.isCancelled, actions.isCurrent() else { return }
                let people = found?.filter { $0.kind == .person && PersonalContactsContract.isValidMatrixUser($0.id) }
                hits = people ?? []
                phase = ContactsDiscoveryPicker.phase(resultCount: people?.count)
                AccessibilityNotification.Announcement(announcement).post()
            }
        }
    }

    private var announcement: String {
        guard let phase else { return "" }
        let words = ContactsDiscoveryPicker.copy(for: phase)
        return [words.title, words.body].compactMap { $0 }.map(text).joined(separator: " ")
    }

    private func reset() {
        lookup?.cancel()
        lookup = nil
        hits = []
        phase = nil
        showsPicker = false
        showsDisclosure = false
    }

    private func text(_ key: ContactsDiscoveryReachPendingCopy.Key) -> String {
        AssistantReachText.text(design, key)
    }
}
