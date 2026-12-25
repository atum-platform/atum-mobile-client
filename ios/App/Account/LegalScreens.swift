import AtumChat
import AtumDesign
import SwiftUI

struct LegalScreen: View {
    let design: LiveDesign
    let openWebPage: (URL) -> Void

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        List {
            Section {
                webRow("src.matrix.legal-copy.copy.terms",
                       url: URL(string: "https://atumplatform.com/terms")!,
                       identifier: "account.legal.terms")
                webRow("src.matrix.legal-copy.copy.privacy",
                       url: URL(string: "https://atumplatform.com/privacy")!,
                       identifier: "account.legal.privacy")
                NavigationLink {
                    LicencesScreen(design: design)
                } label: {
                    rowLabel(copy("src.matrix.legal-copy.copy.openSourceLicences"),
                             indicator: nil)
                }
                .accessibilityIdentifier("account.legal.licences-link")
            } footer: {
                Text(copy("src.matrix.legal-copy.copy.seller"))
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .textCase(nil)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(atum.color(.ground, scheme: scheme).ignoresSafeArea())
        .phoneScreenName(copy("src.matrix.legal-copy.copy.legal"))
        .accessibilityIdentifier("account.legal.screen")
    }

    private func webRow(_ key: String, url: URL, identifier: String) -> some View {
        Button { openWebPage(url) } label: {
            rowLabel(copy(key), indicator: .arrowUpRight)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }

    private func rowLabel(_ title: String, indicator: AtumGlyph?) -> some View {
        HStack(spacing: kit.space(.s3)) {
            Text(title)
                .font(.body)
                .foregroundStyle(atum.color(.ink, scheme: scheme))
            Spacer()
            if let indicator {
                Image(atum.symbol(indicator))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func copy(_ key: String) -> String { design.text(key) }
}

struct LicencesScreen: View {
    let design: LiveDesign
    @Environment(\.colorScheme) private var scheme
    @State private var text: String = Self.cachedText ?? ""
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    @MainActor private static var cachedText: String?

    var body: some View {
        ScrollView {
            Text(verbatim: text)
                .font(.footnote)
                .foregroundStyle(atum.color(.soft, scheme: scheme))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(kit.space(.s4))
        }
        .background(atum.color(.ground, scheme: scheme).ignoresSafeArea())
        .phoneScreenName(design.text("src.matrix.legal-copy.copy.openSourceLicences"))
        .accessibilityIdentifier("account.licences.screen")
        .task {
            if let cached = Self.cachedText {
                text = cached
                return
            }
            let loaded = await Task.detached(priority: .userInitiated) {
                Self.loadLicencesText()
            }.value
            Self.cachedText = loaded
            text = loaded
        }
    }

    nonisolated private static func loadLicencesText() -> String {
        guard let url = Bundle.main.url(forResource: "ThirdPartyLicences", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let licences = try? JSONDecoder().decode([BundledLicence].self, from: data) else { return "" }
        return licences.compactMap { licence -> String? in
            let body: Data?
            if licence.bundle == "design" {
                body = try? AtumDesign.data(for: licence.resource)
            } else {
                body = Bundle.main.url(forResource: licence.resource, withExtension: nil)
                    .flatMap { try? Data(contentsOf: $0) }
            }
            guard let body else { return nil }
            return licence.title + "\n\n" + String(decoding: body, as: UTF8.self)
        }.joined(separator: "\n\n")
    }

    private struct BundledLicence: Decodable {
        let title: String
        let bundle: String
        let resource: String
    }
}

