import AtumChat
import Foundation

/// The About section of an integrated app's side panel (account-settings plan
/// slice 2, §5, §6; desktop `app-bots/manage-sections.tsx`). Filled only from
/// the catalog descriptor's declared facts: `description` and the additive
/// About fields (`atum.app-catalog/1` amendment v1.2). Nothing here names an
/// app, a slug or a URL.
///
/// Hidden (nil) when there is nothing declared to show, so the panel never
/// draws an empty section. Only declared rows exist, in the plan §6 order:
/// description, developer, then Website, Privacy policy, Terms and Support. A
/// link row exists only when the phone's link policy would open its URL
/// (`LinkPolicy.appContentDecision(for:)`, plan §6): a held link is not drawn.
public struct AppAboutPresentation: Equatable, Sendable {
    public enum LinkKind: String, CaseIterable, Equatable, Sendable {
        case website, privacy, terms, support
    }

    public struct Link: Equatable, Identifiable, Sendable {
        public let kind: LinkKind
        public let url: URL
        /// The trailing value of the row: the URL's host.
        public let host: String
        public var id: LinkKind { kind }
    }

    public let description: AppLocalizedCopy?
    public let developerName: String?
    public let links: [Link]

    /// Nil when the descriptor declares nothing the About section can show.
    public init?(app: AppDescriptor) {
        let declared: [(LinkKind, URL?)] = [
            (.website, app.websiteURL), (.privacy, app.privacyURL),
            (.terms, app.termsURL), (.support, app.supportURL),
        ]
        let links = declared.compactMap { kind, url -> Link? in
            guard let url, let host = url.host, !host.isEmpty,
                  LinkPolicy.appContentDecision(for: url) == .allow else { return nil }
            return Link(kind: kind, url: url, host: host)
        }
        guard app.description != nil || app.developerName != nil || !links.isEmpty else { return nil }
        description = app.description
        developerName = app.developerName
        self.links = links
    }
}
