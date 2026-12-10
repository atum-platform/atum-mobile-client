import AtumDesign
import AtumNativeAPI
import SwiftUI

struct AppOnboardingPresentation: Identifiable, Equatable {
    enum Phase: Equatable {
        case loading
        case consent
        case authenticating
        case providerAuthenticating
        case connecting
        case providerConnecting
        case intake([AppIntakeStatus.FieldSpec])
        case providerIntake(ProviderIntakeForm)
        case failed

        var canDismiss: Bool {
            switch self {
            case .authenticating, .connecting: false
            default: true
            }
        }
    }

    let id: UUID
    let app: AppBotPresentation
    let disclosureVersion: Int64
    let locale: AppBotConsentLocale
    let copy: AppOnboardingCopy
    var phase: Phase
    var values: [String: String] = [:]
    var fieldErrors: Set<String> = []
    var formFailed = false
}

struct AppContentPage: Identifiable, Equatable {
    let id = UUID()
    let url: URL
}

struct AppOnboardingSheet: View {
    let presentation: AppOnboardingPresentation
    let design: LiveDesign
    let start: () -> Void
    let retry: () -> Void
    let update: (String, String) -> Void
    let submit: () -> Void
    let dismiss: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.atum) private var atum
    @State private var termsPage: AppContentPage?
    private var kit: AtumKit { design.kit }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: kit.space(.s4)) {
                    AppBotAvatar(app: presentation.app, size: 64)
                    Text(verbatim: presentation.app.name)
                        .font(.title3.weight(.semibold))
                    content
                }
                .frame(maxWidth: 440)
                .padding(.horizontal, kit.space(.s6))
                .padding(.vertical, kit.space(.s6))
                .frame(maxWidth: .infinity)
            }
            .background(design.color("ground", scheme: scheme).ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if presentation.phase.canDismiss {
                        Button(action: dismiss) {
                            (atum?.barIcon(.close) ?? Image("ph.x"))
                        }
                        .accessibilityLabel(copy("src.matrix.chat-copy.copies.dismiss"))
                    }
                }
            }
        }
        .interactiveDismissDisabled(!presentation.phase.canDismiss)
        .atumFullScreenCover(item: $termsPage) { page in
            // REL-B4: the app's own terms, in the browser that never reaches a checkout.
            AppContentBrowser(url: page.url, design: design, entry: .legalPage) { termsPage = nil }.ignoresSafeArea()
        }
        .accessibilityIdentifier("app.onboarding.sheet")
    }

    @ViewBuilder private var content: some View {
        switch presentation.phase {
        case .loading:
            ProgressView().accessibilityLabel(copy("desktop.dm.intake.loading"))
        case .consent:
            Text(verbatim: presentation.copy.consent)
                .font(.body)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let termsURL = presentation.copy.termsURL {
                Button(copy("src.matrix.sign-in-copy.copies.terms")) {
                    termsPage = AppContentPage(url: termsURL)
                }
                .buttonStyle(.plain)
                .foregroundStyle(design.color("actionStrong", scheme: scheme))
            }
            if let atum {
                Button(copy("shared.matrix-action-copy.matrixActionCopy.consentAllow"), action: start)
                    .buttonStyle(AppAccentButtonStyle(app: presentation.app, atum: atum,
                                                      scheme: scheme, size: .large))
                    .accessibilityIdentifier("app.onboarding.start")
            }
        case .authenticating, .providerAuthenticating:
            ProgressView()
            Text(copy("src.matrix.mobile-copy.mobilePhoneCopy.opening"))
                .foregroundStyle(design.color("soft", scheme: scheme))
        case .connecting, .providerConnecting:
            ProgressView()
            Text(verbatim: presentation.copy.connecting)
                .foregroundStyle(design.color("soft", scheme: scheme))
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("app.onboarding.connecting")
        case let .intake(fields):
            intake {
                ForEach(fields) { field in
                    intakeField(name: field.name, kind: field.kind, options: field.options,
                                label: presentation.copy.fieldLabels[field.name] ?? AppOnboardingCopy.readableName(field.name),
                                legacy: true)
                }
            }
        case let .providerIntake(form):
            intake {
                ForEach(form.fields) { field in
                    intakeField(name: field.name, kind: field.kind, options: field.options,
                                label: field.label, legacy: false)
                }
            }
        case .failed:
            Text(verbatim: presentation.copy.failure)
                .foregroundStyle(design.color("danger", scheme: scheme))
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("app.onboarding.failure")
            Button(copy("src.matrix.chat-copy.copies.retry"), action: retry)
                .buttonStyle(.bordered)
        }
    }

    private func intake(@ViewBuilder fields: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: kit.space(.s4)) {
            Text(copy("desktop.dm.intake.title", [.text(presentation.app.name)]))
                .font(.headline)
            Text(copy("desktop.dm.intake.description"))
                .font(.subheadline)
                .foregroundStyle(design.color("soft", scheme: scheme))
            fields()
            if presentation.formFailed {
                Text(copy("desktop.dm.intake.submitFailed"))
                    .font(.footnote)
                    .foregroundStyle(design.color("danger", scheme: scheme))
            }
            if let atum {
                Button(copy("desktop.dm.intake.submit"), action: submit)
                    .buttonStyle(AppAccentButtonStyle(app: presentation.app, atum: atum,
                                                      scheme: scheme, size: .large))
                    .accessibilityIdentifier("app.onboarding.intake.submit")
            }
        }
    }

    private func intakeField(name: String, kind: AppIntakeStatus.FieldSpec.Kind,
                             options: [AppIntakeStatus.FieldSpec.Option]?, label: String,
                             legacy: Bool) -> some View {
        VStack(alignment: .leading, spacing: kit.space(.s2)) {
            Text(verbatim: label).font(.subheadline.weight(.medium))
            if kind == .select, let options {
                Picker(label, selection: valueBinding(name)) {
                    Text(copy("desktop.dm.intake.choose")).tag("")
                    ForEach(options, id: \.value) { option in
                        Text(verbatim: (legacy ? presentation.copy.genderLabels[option.value] : nil)
                             ?? option.label).tag(option.value)
                    }
                }
                .pickerStyle(.menu)
            } else {
                let format = kind == .date ? "YYYY-MM-DD" : kind == .time ? "HH:mm" : nil
                TextField(label, text: valueBinding(name), prompt: legacy ? nil : format.map(Text.init(verbatim:)))
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(kind == .date || kind == .time ? .numbersAndPunctuation : .default)
            }
            if legacy, name == "birth_time", let helper = presentation.copy.birthTimeHelper {
                Text(verbatim: helper)
                    .font(.caption)
                    .foregroundStyle(design.color("soft", scheme: scheme))
            }
            if presentation.fieldErrors.contains(name) {
                let blank = (presentation.values[name] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                Text(copy(legacy || blank ? "desktop.dm.intake.required" : "desktop.dm.intake.submitFailed"))
                    .font(.caption)
                    .foregroundStyle(design.color("danger", scheme: scheme))
                    .accessibilityIdentifier("app.onboarding.field-error.\(name)")
            }
        }
    }

    private func valueBinding(_ name: String) -> Binding<String> {
        Binding(get: { presentation.values[name] ?? "" },
                set: { update(name, $0) })
    }

    private func copy(_ key: String, _ arguments: [AtumCopy.Argument] = []) -> String {
        design.text(key, arguments: arguments)
    }
}
