import AtumChat
import AtumNativeAPI
import SwiftUI
import UIKit

/// The bridge words: the pinned export's value once it carries the key, else
/// `CompanionBridgePendingCopy` (five locales, Neon's locked copy).
@MainActor
enum CompanionBridgeText {
    // PENDING-COPY:src.matrix.mobile-copy.mobilePhoneCopy.companionBridge.<Key.rawValue>
    static func text(_ design: LiveDesign, _ key: CompanionBridgePendingCopy.Key, plan: String? = nil) -> String {
        if design.copy.contains(key.exportKey) {
            return CompanionBridgePendingCopy.fill(design.text(key.exportKey), plan: plan)
        }
        return CompanionBridgePendingCopy.text(key, locale: design.locale, plan: plan)
    }

    static func notNow(_ design: LiveDesign) -> String { design.text("src.matrix.mobile-copy.mobilePhoneCopy.notNow") }
    static func copied(_ design: LiveDesign) -> String { design.text("desktop.common.copied") }
}

/// Where a bridge sits: its words and its stable accessibility identifiers
/// (copy spec §4).
enum MacCompanionBridgeSurface: String, Sendable {
    case modelPicker = "model-picker"
    case planSheet
    case routines
    case workAction = "work-action"
    case firstWin = "first-win"

    var identifier: String {
        self == .planSheet ? "connections.sheet.companion-bridge" : "companion.bridge." + rawValue
    }

    var titleKey: CompanionBridgePendingCopy.Key? {
        switch self {
        case .modelPicker: .modelPickerTitle
        case .planSheet: nil
        case .routines: .routinesTitle
        case .workAction: .workActionTitle
        case .firstWin: .firstWinTitle
        }
    }

    var bodyKey: CompanionBridgePendingCopy.Key {
        switch self {
        case .modelPicker: .modelPickerBody
        case .planSheet: .modelPickerPlanBody
        case .routines: .routinesBody
        case .workAction: .workActionBody
        case .firstWin: .firstWinBody
        }
    }
}

/// One calm card that hands the Mac app to the person's Mac (Decision B4):
/// a title, one line, Send Mac link (the native share sheet), Copy link, and
/// an optional Not now. Modeled on `WorkConsentCard`'s surface. The caller
/// decides visibility (`MacPairingPresence.confirmedNone` only).
struct MacCompanionBridgeCard: View {
    let design: LiveDesign
    let surface: MacCompanionBridgeSurface
    /// Not now; nil draws none.
    var dismiss: (() -> Void)? = nil
    /// Custom native share sheet trigger owned by an enclosing view (Surface 4
    /// keeps the sheet alive independently of card retirement). When nil, uses
    /// SwiftUI's native `ShareLink` directly.
    var onShare: (() -> Void)? = nil
    /// The person copied the link (Surface 4 retires on it).
    var onHandedOff: (() -> Void)? = nil
    /// Inside a `List` row: no outer margins, the row draws the inset.
    var inList = false

    @Environment(\.colorScheme) private var scheme

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        VStack(spacing: kit.space(.s3)) {
            if let titleKey = surface.titleKey {
                Text(CompanionBridgeText.text(design, titleKey))
                    .font(.headline)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier(surface.identifier + ".title")
            }
            Text(CompanionBridgeText.text(design, surface.bodyKey))
                .font(.footnote)
                .foregroundStyle(atum.color(.soft, scheme: scheme))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(surface.identifier + ".body")
            MacCompanionBridgeActions(design: design, surface: surface, dismiss: dismiss,
                                      onShare: onShare, onHandedOff: onHandedOff)
        }
        .padding(kit.space(.s4))
        .frame(maxWidth: .infinity)
        .background {
            RoundedRectangle(cornerRadius: kit.phoneRadius(.lg), style: .continuous)
                .fill(atum.color(.cell, scheme: scheme))
        }
        .padding(.horizontal, inList ? 0 : kit.space(.s3))
        .padding(.vertical, inList ? 0 : kit.space(.s2))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(surface.identifier)
    }
}

/// Send Mac link (native `ShareLink`, no custom share sheet), Copy link with a
/// 1.6 s "Copied" beat and one VoiceOver announcement, and an optional Not
/// now. At accessibility sizes the quiet row stacks so no label clips.
struct MacCompanionBridgeActions: View {
    let design: LiveDesign
    let surface: MacCompanionBridgeSurface
    var dismiss: (() -> Void)? = nil
    var onShare: (() -> Void)? = nil
    var onHandedOff: (() -> Void)? = nil

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copied = false

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        VStack(spacing: kit.space(.s1)) {
            shareControl
                .buttonStyle(AtumPrimaryButtonStyle(atum: atum, scheme: scheme))
                .accessibilityLabel(CompanionBridgeText.text(design, .a11ySendMacLinkLabel))
                .accessibilityHint(CompanionBridgeText.text(design, .a11ySendMacLinkHint))
                .accessibilityIdentifier(surface.identifier + ".share")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: kit.space(.s4)) { quietButtons }
                VStack(spacing: 0) { quietButtons }
            }
        }
    }

    @ViewBuilder private var shareControl: some View {
        if let onShare {
            Button(action: onShare) {
                Text(CompanionBridgeText.text(design, .sendMacLink))
                    .frame(maxWidth: .infinity)
            }
        } else {
            ShareLink(item: CompanionBridgePendingCopy.downloadURL,
                      subject: Text(CompanionBridgeText.text(design, .shareSubject)),
                      message: Text(CompanionBridgeText.text(design, .shareMessage))) {
                Text(CompanionBridgeText.text(design, .sendMacLink))
                    .frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder private var quietButtons: some View {
        Button(action: copy) {
            HStack(spacing: kit.space(.s1)) {
                if copied {
                    Image(atum.symbol(.check)).accessibilityHidden(true)
                }
                Text(copied ? CompanionBridgeText.copied(design) : CompanionBridgeText.text(design, .copyLink))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(AtumQuietButtonStyle(atum: atum, scheme: scheme))
        .disabled(copied)
        .accessibilityLabel(copied ? CompanionBridgeText.copied(design)
                                   : CompanionBridgeText.text(design, .a11yCopyLinkLabel))
        .accessibilityIdentifier(surface.identifier + ".copy")
        if let dismiss {
            Button(CompanionBridgeText.notNow(design), action: dismiss)
                .buttonStyle(AtumQuietButtonStyle(atum: atum, scheme: scheme))
                .accessibilityIdentifier(surface.identifier + ".dismiss")
        }
    }

    private func copy() {
        guard !copied else { return }
        UIPasteboard.general.string = CompanionBridgePendingCopy.downloadURL.absoluteString
        withMotion(.quick, reduceMotion: reduceMotion) { copied = true }
        UIAccessibility.post(notification: .announcement, argument: CompanionBridgeText.text(design, .copiedToast))
        Task { @MainActor in
            try? await Task.sleep(for: WorkConsentAllowPhase.confirmationBeat)
            withMotion(.quick, reduceMotion: reduceMotion) { copied = false }
            onHandedOff?()
        }
    }
}

/// Native iOS share sheet hosted by an enclosing view (`ChatScreen`) so Surface
/// 4 can retire cleanly the moment sharing finishes, without closing the share
/// sheet underneath the user or relying on gestures VoiceOver skips.
struct MacCompanionShareSheet: UIViewControllerRepresentable {
    let subject: String
    let message: String
    let url: URL
    let onComplete: @MainActor @Sendable (Bool) -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let source = MacCompanionShareItemSource(url: url, subject: subject, message: message)
        let controller = UIActivityViewController(activityItems: [source], applicationActivities: nil)
        let finish = onComplete
        controller.completionWithItemsHandler = { _, completed, _, _ in
            Task { @MainActor in finish(completed) }
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

private final class MacCompanionShareItemSource: NSObject, UIActivityItemSource {
    let url: URL
    let subject: String
    let message: String

    init(url: URL, subject: String, message: String) {
        self.url = url
        self.subject = subject
        self.message = message
    }

    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any {
        url
    }

    func activityViewController(_ activityViewController: UIActivityViewController,
                                itemForActivityType activityType: UIActivity.ActivityType?) -> Any? {
        "\(message)\n\(url.absoluteString)"
    }

    func activityViewController(_ activityViewController: UIActivityViewController,
                                subjectForActivityType activityType: UIActivity.ActivityType?) -> String {
        subject
    }
}
