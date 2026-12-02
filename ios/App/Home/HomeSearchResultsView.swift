import AtumChat
import AtumNativeAPI
import SwiftUI

// ML3 S1/S2 Home search views: mockup M1 (`m1-p-results`) and desktop #158
// (`roster-message-results.tsx`). Values come from `HomeSearchController.shown`;
// these views only draw them. SRCH1 (owner, 1 Dec 2026) removed desktop #190's
// roster filter funnel from the phone; the search scope now sits in the
// full-screen search's Messages tab (`HomeChatsSearch.swift`).

/// Search and filter words from the pinned export.
@MainActor
struct HomeSearchWords {
    let design: LiveDesign

    func text(_ key: ChatSearchCopyKey) -> String {
        design.text(key.rawValue)
    }

    /// A quick filter chip's name (SMALL1), the funnel's old words.
    func filter(_ filter: ChatRoomListFilter) -> String {
        switch filter {
        case .all: text(.filterAll)
        case .unread: text(.filterUnread)
        case .favourites: text(.filterFavourites)
        }
    }

    /// The one coverage line; a match day reads as the reader's short date.
    func coverage(_ line: ChatSearchCoverageLine) -> String {
        let locale = Locale(identifier: design.locale)
        return line.text(word: { design.text($0.rawValue, words: $1) }) { milliseconds in
            Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1000)
                .formatted(.dateTime.day().month(.abbreviated).locale(locale))
        }
    }
}

/// M1 decision 2: one card per chat, under the chat's face and name, the
/// company's name trailing for a company chat only (owner decision Q1).
/// Each hit is its own button: the snippet with the match marked, then
/// "Sender · time", a small lock after the time for a private hit.
struct HomeMessageGroupCard<Face: View>: View {
    let design: LiveDesign
    let group: ChatSearchResultGroup<HomeMessageHit>
    let roomName: String
    let query: String
    let time: (Int64) -> String
    let disabled: Bool
    let open: (HomeMessageHit) -> Void
    @ViewBuilder let face: () -> Face
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.displayScale) private var displayScale
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            ForEach(Array(group.hits.enumerated()), id: \.element.id) { index, hit in
                if index > 0 {
                    Rectangle()
                        .fill(atum.color(.frame, scheme: scheme))
                        .frame(height: 1 / displayScale) // design-lint: allow hairline
                }
                hitButton(hit)
            }
        }
        .background(atum.color(.cell, scheme: scheme),
                    in: RoundedRectangle(cornerRadius: kit.phoneRadius(.lg), style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.messages.room.\(group.roomID)")
    }

    private var header: some View {
        HStack(spacing: kit.space(.s2)) {
            face()
                .accessibilityHidden(true)
            Text(verbatim: roomName)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
            Spacer(minLength: kit.space(.s2))
            if let label = group.hits.first?.companyLabel {
                Text(verbatim: label)
                    .font(.footnote)
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, kit.space(.s4))
        .padding(.top, kit.space(.s3))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func hitButton(_ hit: HomeMessageHit) -> some View {
        Button { open(hit) } label: {
            VStack(alignment: .leading, spacing: kit.space(.s1)) {
                Text(marked(hit.snippet))
                    .font(.body)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 6 : 3)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: kit.space(.s1)) {
                    Text(verbatim: meta(hit))
                        .font(.footnote)
                        .foregroundStyle(atum.color(.muted, scheme: scheme))
                        .lineLimit(1)
                    if hit.isPrivate {
                        Image(atum.symbol(.lock))
                            .font(.caption2)
                            .foregroundStyle(atum.color(.muted, scheme: scheme))
                            .accessibilityHidden(true)
                    }
                }
            }
            .padding(.horizontal, kit.space(.s4))
            .padding(.vertical, kit.space(.s3))
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [roomName, hit.snippet, meta(hit)].joined(separator: ", ")))
        .accessibilityIdentifier("home.messages.\(hit.target.eventID)")
    }

    private func meta(_ hit: HomeMessageHit) -> String {
        [hit.senderName, time(hit.timestamp)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The query's places in the snippet, bold on the quiet selection fill.
    /// The snippet itself is never searched again to choose what opens.
    private func marked(_ snippet: String) -> AttributedString {
        var text = AttributedString(snippet)
        for range in ChatSearchSnippetMarks.ranges(in: snippet, query: query) {
            guard let marked = Range(range, in: text) else { continue }
            text[marked].inlinePresentationIntent = .stronglyEmphasized
            text[marked].backgroundColor = atum.kitColor(.fillSelected, scheme: scheme)
        }
        return text
    }
}

/// M1 decision 4: one quiet line at the foot of the results.
struct HomeSearchCoverageLine: View {
    let design: LiveDesign
    let line: ChatSearchCoverageLine
    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        Text(verbatim: HomeSearchWords(design: design).coverage(line))
            .font(.footnote)
            .foregroundStyle(atum.color(.muted, scheme: scheme))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("home.search.coverage")
    }
}
