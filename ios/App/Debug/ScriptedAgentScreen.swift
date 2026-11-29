#if DEBUG
import AtumChat
import AtumNativeAPI
import Foundation
import Observation
import UIKit

/// Debug only: `-AtumScriptedAgentScreen <mode>` on `chat.agent-desk` gives
/// the chat a scripted Screen (W4-AG2) so a simulator capture needs no
/// controller. It drives the real page through `AgentScreenDriving` with a
/// synthetic RGBX frame (a drawn sign-in page), and answers each action as
/// the engine would. Input and actions go to the UI probe (`agent-screen.txt`).
/// Release builds compile none of this.
@MainActor @Observable
final class ScriptedAgentScreen: AgentScreenDriving {
    enum Mode: String {
        /// The agent drives; Take over gives control, with an ask to continue.
        case watching
        /// In control in a legacy encrypted chat: plain Hand back only.
        case legacy
        /// Another window holds control.
        case elsewhere
        /// The stream failed.
        case lost
        /// The stream never attaches.
        case connecting
        case idle
        case ownerOnly = "owner-only"
        case unavailable
    }

    static let flag = "-AtumScriptedAgentScreen"
    static var mode: Mode? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return Mode(rawValue: arguments[index + 1])
    }

    static func entry(scenario: String) -> AgentScreenEntry? {
        guard scenario == ScriptedScenario.chatAgentDesk.rawValue, let mode else { return nil }
        let screen = ScriptedAgentScreen(mode: mode)
        return AgentScreenEntry(identity: .scripted(scenario)) { screen }
    }

    let mode: Mode
    private(set) var snapshot: AgentScreenSnapshot
    private(set) var frame: AgentScreenFrame?
    private(set) var isStopped = false

    init(mode: Mode) {
        self.mode = mode
        snapshot = AgentScreenSnapshot(phase: .idle, statusKnown: false)
    }

    func discover(follow: Bool) async {
        switch mode {
        case .ownerOnly: snapshot = AgentScreenSnapshot(phase: .idle, problem: .ownerOnly, statusKnown: false)
        default: snapshot = AgentScreenSnapshot(phase: .idle, statusKnown: true, running: mode != .idle)
        }
    }

    func watch() async {
        UITestProbe.append("watch", to: "agent-screen.txt")
        switch mode {
        case .ownerOnly:
            snapshot = AgentScreenSnapshot(phase: .idle, problem: .ownerOnly, statusKnown: false)
        case .unavailable:
            snapshot = AgentScreenSnapshot(phase: .idle, problem: .unavailable, statusKnown: false)
        case .idle:
            snapshot = AgentScreenSnapshot(phase: .idle, statusKnown: true)
        case .connecting:
            snapshot = AgentScreenSnapshot(phase: .connecting, statusKnown: true, running: true)
        case .lost:
            frame = nil
            snapshot = AgentScreenSnapshot(phase: .idle, problem: .streamLost, statusKnown: true, running: true)
        case .elsewhere:
            showFrame(heldByHuman: true, control: false)
        case .watching:
            showFrame(heldByHuman: false, control: false)
        case .legacy:
            showFrame(heldByHuman: true, control: true)
        }
    }

    func reconnect() async {
        UITestProbe.append("reconnect", to: "agent-screen.txt")
        await watch()
    }

    func takeControl() async {
        UITestProbe.append("take over", to: "agent-screen.txt")
        guard frame != nil else { return }
        snapshot.phase = .connecting
        try? await Task.sleep(for: .milliseconds(300))
        showFrame(heldByHuman: true, control: true)
    }

    func handBack() async { await release("hand back") }
    func handBackAndContinue() async { await release("hand back and continue") }
    func forceRelease() async { await release("force") }

    func stop() { isStopped = true }

    func closeViewer() {
        UITestProbe.append("close", to: "agent-screen.txt")
        frame = nil
        snapshot = AgentScreenSnapshot(phase: .idle, statusKnown: true, running: mode != .idle)
    }

    @discardableResult
    func sendKeys(_ keysyms: [UInt32]) -> Bool {
        guard snapshot.inputEnabled else { return false }
        for keysym in keysyms {
            sendInput(.key(keysym: keysym, down: true))
            sendInput(.key(keysym: keysym, down: false))
        }
        return true
    }

    @discardableResult
    func sendInput(_ input: AgentScreenInput) -> Bool {
        guard snapshot.inputEnabled else { return false }
        switch input {
        case let .pointer(x, y, buttons): UITestProbe.append("pointer \(x) \(y) \(buttons)", to: "agent-screen.txt")
        case let .key(keysym, down): UITestProbe.append("key \(keysym) \(down)", to: "agent-screen.txt")
        }
        return true
    }

    private func release(_ action: String) async {
        UITestProbe.append(action, to: "agent-screen.txt")
        snapshot.phase = .handingBack
        snapshot.inputEnabled = false
        try? await Task.sleep(for: .milliseconds(600))
        showFrame(heldByHuman: false, control: false)
    }

    private func showFrame(heldByHuman: Bool, control: Bool) {
        frame = Self.signInFrame
        let legacy = mode == .legacy
        snapshot = AgentScreenSnapshot(
            phase: control ? .controlling : .watching, statusKnown: true, running: true,
            heldByHuman: heldByHuman, viewerHasControl: control, hasFrame: true, inputEnabled: control,
            canContinue: control && !legacy, continuationSupported: !legacy, hasAsk: true)
    }

    /// A 1280 × 800 browser frame: a sign-in form on a quiet page, drawn once
    /// and copied into RGBX rows exactly as the RFB decoder hands them over.
    static let signInFrame: AgentScreenFrame = {
        let width = 1280, height = 800
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { context in
            let cg = context.cgContext
            UIColor(white: 0.97, alpha: 1).setFill()
            cg.fill(CGRect(x: 0, y: 0, width: width, height: height))
            UIColor(white: 0.9, alpha: 1).setFill()
            cg.fill(CGRect(x: 0, y: 0, width: width, height: 56))
            UIColor.white.setFill()
            UIBezierPath(roundedRect: CGRect(x: 160, y: 14, width: 960, height: 28), cornerRadius: 14).fill() // design-lint: allow: pixels of the synthetic remote frame, not phone UI
            draw("accounts.example.com/signin", at: CGPoint(x: 180, y: 19), size: 16, color: UIColor(white: 0.4, alpha: 1))
            UIColor.white.setFill()
            UIBezierPath(roundedRect: CGRect(x: 400, y: 160, width: 480, height: 460), cornerRadius: 16).fill() // design-lint: allow: pixels of the synthetic remote frame, not phone UI
            draw("Sign in", at: CGPoint(x: 440, y: 200), size: 34, color: .black, bold: true)
            draw("to continue to Example Mail", at: CGPoint(x: 440, y: 250), size: 18, color: UIColor(white: 0.35, alpha: 1))
            for (index, label) in ["Email", "Password"].enumerated() {
                let y = 310 + index * 100
                draw(label, at: CGPoint(x: 440, y: y), size: 16, color: UIColor(white: 0.3, alpha: 1))
                UIColor(white: 0.75, alpha: 1).setStroke()
                let field = UIBezierPath(roundedRect: CGRect(x: 440, y: y + 26, width: 400, height: 48), cornerRadius: 8) // design-lint: allow: pixels of the synthetic remote frame, not phone UI
                field.lineWidth = 2
                field.stroke()
            }
            UIColor(red: 0.1, green: 0.35, blue: 0.85, alpha: 1).setFill()
            UIBezierPath(roundedRect: CGRect(x: 440, y: 540, width: 400, height: 52), cornerRadius: 26).fill() // design-lint: allow: pixels of the synthetic remote frame, not phone UI
            draw("Next", at: CGPoint(x: 616, y: 552), size: 20, color: .white, bold: true)
        }
        var pixels = Data(count: width * height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress, let cgImage = image.cgImage,
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: base, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return AgentScreenFrame(width: width, height: height, pixels: pixels)
    }()

    private static func draw(_ text: String, at point: CGPoint, size: CGFloat, color: UIColor, bold: Bool = false) {
        let font = bold ? UIFont.boldSystemFont(ofSize: size) : UIFont.systemFont(ofSize: size)
        (text as NSString).draw(at: point, withAttributes: [.font: font, .foregroundColor: color])
    }
}
#endif
