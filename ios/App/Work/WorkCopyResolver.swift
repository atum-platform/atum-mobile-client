import AtumChat
import AtumDesign
import AtumNativeAPI
import SwiftUI

/// RD-7 Work words for `ios/App/Work/*`: the pinned export's value once it carries a
/// key, else `WorkPendingCopy` (Neon's locked five-locale copy, 174 keys). The 40
/// reused pinned keys go straight to `LiveDesign`; the NF-4b bridge and phone-approval
/// keys go through their own pending tables (`CompanionBridgeText`, `PhoneApprovalCopy`).
@MainActor
struct WorkCopyResolver {
    typealias P = MobileWorkPresentation

    let design: LiveDesign

    /// The app language every formatter and pending table follows.
    var language: String { design.locale }

    // PENDING-COPY:src.matrix.mobile-work.copy.copies.<Key.rawValue>
    func pending(_ key: WorkPendingCopy.Key, _ argument: P.Argument? = nil) -> String {
        if design.copy.contains(key.exportKey) {
            return design.text(key.exportKey, arguments: argument.map(Self.exportArgument).map { [$0] } ?? [])
        }
        return P.fill(WorkPendingCopy.template(key, locale: language), argument)
    }

    func pinned(_ key: P.PinnedKey, _ argument: P.Argument? = nil) -> String {
        design.text(key.rawValue, arguments: argument.map(Self.exportArgument).map { [$0] } ?? [])
    }

    func callAsFunction(_ text: P.Text) -> String {
        switch text {
        case let .pending(key, argument):
            return pending(key, argument)
        case let .pinned(key, argument):
            return pinned(key, argument)
        case let .diffSummary(files, additions, deletions):
            let filesText = callAsFunction(P.diffFiles(files))
            if design.copy.contains(WorkPendingCopy.Key.diffSummary.exportKey) {
                return design.text(WorkPendingCopy.Key.diffSummary.exportKey,
                                   arguments: [.text(filesText), .number(Int64(additions)), .number(Int64(deletions))])
            }
            return WorkPendingCopy.diffSummary(files: filesText, additions: additions, deletions: deletions,
                                               locale: language)
        }
    }

    func callAsFunction(_ text: P.Text?) -> String? {
        text.map { callAsFunction($0) }
    }

    private static func exportArgument(_ argument: P.Argument) -> AtumCopy.Argument {
        switch argument {
        case let .text(value): return .text(value)
        case let .count(value): return .number(Int64(value))
        }
    }
}

// MARK: - Shared Work chrome

/// Tone → Kit colour role.
extension MobileWorkPresentation.Tone {
    var kitRole: AtumKit.ColorRole {
        switch self {
        case .neutral: return .ink3
        case .attention: return .warn
        case .active: return .ink
        case .success: return .ok
        case .danger: return .danger
        }
    }
}

/// A compact status chip: a tone dot and a caption label.
struct WorkStatusChip: View {
    let design: LiveDesign
    let text: String
    let tone: MobileWorkPresentation.Tone

    @Environment(\.colorScheme) private var scheme
    private var kit: AtumKit { design.kit }

    var body: some View {
        AtumCapsulePill(
            text: text,
            lead: .dot(kit.color(tone.kitRole, scheme: scheme)),
            font: kit.font(.caption),
            foreground: kit.color(.ink2, scheme: scheme),
            background: kit.color(.fillQuiet, scheme: scheme),
            horizontalPadding: kit.space(.s2),
            verticalPadding: kit.space(.s1),
            leadSpacing: kit.space(.s1),
            lineLimit: 2,
            fixedSizeHorizontal: false
        )
        .accessibilityElement(children: .combine)
    }
}
