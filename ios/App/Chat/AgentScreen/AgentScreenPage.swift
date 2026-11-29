import AtumChat
import AtumDesign
import AtumNativeAPI
import SwiftUI
import UIKit

/// The agent's Screen (desktop #181, `src/matrix/agent-screen/pane.tsx`): the
/// agent's own cloud browser, live. One bar (a quiet chip, at most one action
/// and Reconnect), the screen, one muted line. In control, the screen wears an
/// ink ring instead of colour (`pane.css`). The phone is compact, so like
/// desktop's compact workbench it covers the chat, with a visible way back
/// (`workbench.tsx:802-817`).
struct AgentScreenPage: View {
    let screen: any AgentScreenDriving
    let design: LiveDesign
    /// The agent's name as the chat shows it. Never translated.
    let name: String
    let close: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var keyboardShown = false

    private var kit: AtumKit { design.kit }
    private var highContrast: Bool { contrast == .increased }

    var body: some View {
        let presentation = AgentScreenPresentation(screen.snapshot)
        NavigationStack {
            Group {
                if let card = presentation.card {
                    stateCard(card)
                } else {
                    pane(presentation)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(kit.color(.ground, scheme: scheme).ignoresSafeArea())
            .phoneScreenName(AgentScreenText.text(design, .tab))
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: close) {
                        Label(design.text(AgentScreenCopyKey.backToChat), image: design.symbol("ChevronLeft"))
                            .labelStyle(.titleAndIcon)
                    }
                    // The toolbar otherwise derives its name from the visible title.
                    .accessibilityRepresentation {
                        Button(action: close) {
                            Text(verbatim: design.text(AgentScreenCopyKey.backToChatLabel))
                        }
                    }
                    .accessibilityIdentifier("agentScreen.back")
                }
            }
        }
        .atumDesign(design)
        .accessibilityIdentifier("agentScreen.page")
        .task { await screen.watch() }
        .onChange(of: scenePhase) { _, phase in
            // Backgrounding drops the viewer (`LiveAppModel.sceneEnteredBackground`);
            // the page still open on return asks for it again.
            if phase == .active { Task { await screen.watch() } }
        }
        .onChange(of: presentation.keyboard) { _, available in
            if !available { keyboardShown = false }
        }
        .onChange(of: presentation.chip) { _, chip in
            // Desktop's chip is a live status (`role="status"`).
            guard presentation.card == nil else { return }
            AccessibilityNotification.Announcement(AgentScreenText.text(design, chip.copyKey, name: name)).post()
        }
        .onDisappear { screen.closeViewer() }
    }

    // MARK: Whole-pane states (`pane.tsx:276-300`)

    private func stateCard(_ card: AgentScreenPresentation.Card) -> some View {
        let text = AgentScreenText.text(design, card.copyKey, name: name)
        return VStack(spacing: kit.space(.s2)) {
            Image(design.symbol("Monitor"))
                .font(.title)
                .foregroundStyle(kit.color(.ink2, scheme: scheme))
                .frame(width: 52, height: 52)
                .background(kit.color(.fillQuiet, scheme: scheme), in: Circle())
                .padding(.bottom, kit.space(.s2))
                .accessibilityHidden(true)
            Text(verbatim: text)
                .font(card == .idle ? kit.font(.body) : kit.font(.headline))
                .foregroundStyle(kit.color(card == .idle && !highContrast ? .ink3 : .ink, scheme: scheme))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 360)
        }
        .padding(.horizontal, kit.space(.s5))
        .padding(.vertical, kit.space(.s6))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityIdentifier("agentScreen.card")
    }

    // MARK: The pane (`pane.tsx:322-401`)

    private func pane(_ presentation: AgentScreenPresentation) -> some View {
        VStack(spacing: 0) {
            bar(presentation)
            Rectangle()
                .fill(kit.color(highContrast ? .line2 : .line, scheme: scheme))
                .frame(height: highContrast ? 1 : 0.5)
                .accessibilityHidden(true)
            stage(presentation)
                .padding(.horizontal, kit.space(.s3))
                .padding(.top, kit.space(.s3))
            if let line = presentation.line {
                Text(verbatim: AgentScreenText.line(design, line, name: name))
                    .font(kit.font(.caption))
                    .foregroundStyle(kit.color(highContrast ? .ink2 : .ink3, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, kit.space(.s4))
                    .padding(.top, kit.space(.s2))
                    .padding(.bottom, kit.space(.s3))
                    .accessibilityIdentifier("agentScreen.line")
            }
        }
        .background(alignment: .topLeading) {
            if presentation.keyboard {
                AgentScreenKeyCapture(isActive: $keyboardShown) { screen.sendKeys($0) }
                    .frame(width: 1, height: 1)
                    .accessibilityHidden(true)
            }
        }
    }

    private func bar(_ presentation: AgentScreenPresentation) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: kit.space(.s2)) {
                chip(presentation)
                Spacer(minLength: kit.space(.s2))
                actions(presentation)
            }
            VStack(alignment: .leading, spacing: kit.space(.s2)) {
                chip(presentation)
                HStack(spacing: kit.space(.s2)) {
                    actions(presentation)
                }
            }
        }
        .frame(minHeight: 44)
        .padding(.leading, kit.space(.s4))
        .padding(.trailing, kit.space(.s3))
        .padding(.vertical, kit.space(.s2))
    }

    private func chip(_ presentation: AgentScreenPresentation) -> some View {
        HStack(spacing: kit.space(.s2)) {
            Circle()
                .fill(kit.color(presentation.inControl ? .ink : .ink3, scheme: scheme))
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(verbatim: AgentScreenText.text(design, presentation.chip.copyKey, name: name))
                .font(kit.font(.callout).weight(.semibold))
                .foregroundStyle(kit.color(highContrast ? .ink : .ink2, scheme: scheme))
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityIdentifier("agentScreen.chip")
    }

    @ViewBuilder private func actions(_ presentation: AgentScreenPresentation) -> some View {
        if presentation.showsForce {
            Button(AgentScreenText.text(design, .handBackForce)) {
                Task { await screen.forceRelease() }
            }
            .buttonStyle(AtumKitButtonStyle(kind: .secondary, height: .regular))
            .disabled(!presentation.forceEnabled)
            .accessibilityHint(AgentScreenText.text(design, .handBackForceHint))
            .accessibilityIdentifier("agentScreen.force")
        }
        Button(AgentScreenText.text(design, presentation.primary.copyKey)) {
            Task {
                switch presentation.primary {
                case .takeOver: await screen.takeControl()
                case .handBack: await screen.handBack()
                case .handBackContinue: await screen.handBackAndContinue()
                }
            }
        }
        .buttonStyle(AtumKitButtonStyle(kind: .primary, height: .regular))
        .disabled(!presentation.primaryEnabled)
        .accessibilityIdentifier("agentScreen.primary")
        if presentation.keyboard {
            iconButton("Keyboard", label: AgentScreenText.pending(design, .keyboard), id: "agentScreen.keyboard") {
                keyboardShown.toggle()
            }
            .accessibilityAddTraits(keyboardShown ? .isSelected : [])
        }
        iconButton("RefreshCw", label: AgentScreenText.text(design, .reconnect), id: "agentScreen.reconnect") {
            Task { await screen.reconnect() }
        }
        .disabled(!presentation.reconnectEnabled)
    }

    private func iconButton(_ glyph: String, label: String, id: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(design.symbol(glyph))
                .font(.body)
                .foregroundStyle(kit.color(.ink2, scheme: scheme))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityShowsLargeContentViewer { Label(label, image: design.symbol(glyph)) }
        .accessibilityIdentifier(id)
    }

    // MARK: The stage

    private func stage(_ presentation: AgentScreenPresentation) -> some View {
        let radius = kit.radius(.lg)
        return ZStack {
            kit.color(.sunk, scheme: scheme)
            if let frame = screen.frame {
                AgentScreenCanvas(frame: frame, inputEnabled: presentation.inControl,
                                  label: AgentScreenText.text(design, .tab),
                                  value: AgentScreenText.text(design, presentation.chip.copyKey, name: name)) {
                    screen.sendInput($0)
                }
            }
            if let overlay = presentation.overlay {
                stageOverlay(overlay)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(kit.color(presentation.inControl ? .ink : (highContrast ? .line2 : .line),
                                        scheme: scheme),
                              lineWidth: presentation.inControl ? 2 : (highContrast ? 1 : 0.5))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .motion(.quick, value: presentation.inControl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private func stageOverlay(_ overlay: AgentScreenPresentation.Overlay) -> some View {
        let title = AgentScreenText.text(design, overlay.copyKey)
        switch overlay {
        case .connecting:
            HStack(spacing: kit.space(.s2)) {
                ProgressView()
                    .accessibilityHidden(true)
                Text(verbatim: title)
                    .font(kit.font(.body))
                    .foregroundStyle(kit.color(highContrast ? .ink2 : .ink3, scheme: scheme))
                    .multilineTextAlignment(.center)
            }
            .padding(kit.space(.s4))
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.updatesFrequently)
            .accessibilityIdentifier("agentScreen.connecting")
        case .streamLost, .controlMoved:
            VStack(spacing: kit.space(.s3)) {
                Text(verbatim: title)
                    .font(kit.font(.headline))
                    .foregroundStyle(kit.color(.ink, scheme: scheme))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("agentScreen.lost")
                Button(AgentScreenText.text(design, .reconnect)) {
                    Task { await screen.reconnect() }
                }
                .buttonStyle(AtumKitButtonStyle(kind: .secondary, height: .regular))
                .accessibilityIdentifier("agentScreen.retry")
            }
            .padding(kit.space(.s5))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(kit.color(.sunk, scheme: scheme))
            // Desktop's `role="alert"`.
            .onAppear { AccessibilityNotification.Announcement(title).post() }
        }
    }
}

/// The live framebuffer, aspect-fit and centred, as one image element. In
/// control, a touch is the pointer: down presses the primary button where it
/// lands, a drag moves with it held, lifting releases it.
private struct AgentScreenCanvas: View {
    let frame: AgentScreenFrame
    let inputEnabled: Bool
    let label: String
    let value: String
    let send: (AgentScreenInput) -> Bool

    @State private var lastPressedPixel: (x: UInt16, y: UInt16)?

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            Group {
                if let image = AgentScreenImage.make(frame) {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.medium)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: size.width, height: size.height)
                }
            }
            .contentShape(Rectangle())
            .gesture(AgentScreenTouchGesture(
                enabled: inputEnabled,
                move: { point in
                    guard inputEnabled, let pixel = pixel(point, size) else { return }
                    if let lastPressedPixel, lastPressedPixel.x == pixel.x, lastPressedPixel.y == pixel.y { return }
                    if lastPressedPixel == nil {
                        _ = send(.pointer(x: pixel.x, y: pixel.y, buttons: 0))
                    }
                    if send(.pointer(x: pixel.x, y: pixel.y, buttons: 1)) {
                        lastPressedPixel = pixel
                    }
                },
                finish: { point in release(at: point.flatMap { pixel($0, size) }) }))
        }
        .onChange(of: inputEnabled) { _, enabled in if !enabled { release() } }
        .onDisappear { release() }
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(value)
        .accessibilityAddTraits(inputEnabled ? [.isImage, .allowsDirectInteraction] : .isImage)
        .accessibilityIdentifier("agentScreen.canvas")
    }

    private func pixel(_ point: CGPoint, _ size: CGSize) -> (x: UInt16, y: UInt16)? {
        AgentScreenPointer.pixel(at: point, in: size, frameWidth: frame.width, frameHeight: frame.height)
    }

    private func release(at liftedPixel: (x: UInt16, y: UInt16)? = nil) {
        guard let lastPressedPixel else { return }
        self.lastPressedPixel = nil
        let pixel = liftedPixel ?? lastPressedPixel
        _ = send(.pointer(x: pixel.x, y: pixel.y, buttons: 0))
    }
}

/// Recognize the press at touch-down and receive UIKit's explicit cancellation.
private struct AgentScreenTouchGesture: UIGestureRecognizerRepresentable {
    let enabled: Bool
    let move: (CGPoint) -> Void
    let finish: (CGPoint?) -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer()
        recognizer.minimumPressDuration = 0
        recognizer.isEnabled = enabled
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        if recognizer.isEnabled != enabled { recognizer.isEnabled = enabled }
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began, .changed: move(context.converter.location(in: .local))
        case .ended: finish(context.converter.location(in: .local))
        case .cancelled, .failed: finish(nil)
        default: break
        }
    }
}

/// The iPhone keyboard while in control: each typed character goes to the
/// agent's browser as an X11 key press and release. No autocorrection, no
/// clipboard: the native client sends no ClientCutText.
struct AgentScreenKeyCapture: UIViewRepresentable {
    @Binding var isActive: Bool
    let send: ([UInt32]) -> Bool

    func makeUIView(context: Context) -> KeyView {
        let view = KeyView()
        view.send = send
        return view
    }

    func updateUIView(_ view: KeyView, context: Context) {
        view.send = send
        if isActive, !view.isFirstResponder {
            Task { @MainActor in _ = view.becomeFirstResponder() }
        } else if !isActive, view.isFirstResponder {
            view.resignFirstResponder()
        }
    }

    static func dismantleUIView(_ view: KeyView, coordinator: ()) {
        view.resignFirstResponder()
    }

    final class KeyView: UIView, UIKeyInput {
        var send: (([UInt32]) -> Bool)?
        var autocorrectionType: UITextAutocorrectionType = .no
        var autocapitalizationType: UITextAutocapitalizationType = .none
        var spellCheckingType: UITextSpellCheckingType = .no
        var smartQuotesType: UITextSmartQuotesType = .no
        var smartDashesType: UITextSmartDashesType = .no
        var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
        var keyboardType: UIKeyboardType = .default
        var returnKeyType: UIReturnKeyType = .default

        override var canBecomeFirstResponder: Bool { true }
        var hasText: Bool { true }

        func insertText(_ text: String) {
            let keysyms = AgentScreenPointer.keysyms(for: text)
            if !keysyms.isEmpty { _ = send?(keysyms) }
        }

        func deleteBackward() { _ = send?([AgentScreenPointer.backspace]) }
    }
}
