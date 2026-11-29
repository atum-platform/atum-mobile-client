import AtumChat
import Foundation

/// The engine's observable state, flattened to plain values so the page and
/// its scripted fixture share one mapping (`AgentScreenPresentation`).
@available(macOS 14.0, *)
public struct AgentScreenSnapshot: Equatable, Sendable {
    public var phase: AgentScreen.Phase
    public var problem: AgentScreen.Problem?
    /// A status read has arrived for this owner and agent.
    public var statusKnown: Bool
    public var running: Bool
    public var heldByHuman: Bool
    public var viewerHasControl: Bool
    public var hasFrame: Bool
    public var inputEnabled: Bool
    public var canContinue: Bool
    public var continuationSupported: Bool
    public var hasAsk: Bool

    public init(phase: AgentScreen.Phase, problem: AgentScreen.Problem? = nil, statusKnown: Bool,
                running: Bool = false, heldByHuman: Bool = false, viewerHasControl: Bool = false,
                hasFrame: Bool = false, inputEnabled: Bool = false, canContinue: Bool = false,
                continuationSupported: Bool = true, hasAsk: Bool = false) {
        self.phase = phase
        self.problem = problem
        self.statusKnown = statusKnown
        self.running = running
        self.heldByHuman = heldByHuman
        self.viewerHasControl = viewerHasControl
        self.hasFrame = hasFrame
        self.inputEnabled = inputEnabled
        self.canContinue = canContinue
        self.continuationSupported = continuationSupported
        self.hasAsk = hasAsk
    }
}

@available(macOS 14.0, *)
extension AgentScreen {
    public var snapshot: AgentScreenSnapshot {
        let phase = phase
        return AgentScreenSnapshot(
            phase: phase, problem: problem, statusKnown: status != nil,
            running: status?.running == true, heldByHuman: status?.holder == .human,
            viewerHasControl: phase != .watching && status?.viewerHasControl == true, hasFrame: frame != nil,
            inputEnabled: inputEnabled, canContinue: canContinue,
            continuationSupported: continuationSupported, hasAsk: hasAsk)
    }
}

/// What desktop's Screen pane draws for a state (`src/matrix/agent-screen/
/// pane.tsx:276-401`): a whole-pane state, or one bar (a chip, at most one
/// action, Reconnect), the stage with its overlay, and one line under it.
@available(macOS 14.0, *)
public struct AgentScreenPresentation: Equatable, Sendable {
    public enum Card: Equatable, Sendable { case ownerOnly, unavailable, idle }
    public enum Chip: Equatable, Sendable { case agentUsing, youControl, handingBack, elsewhere }
    public enum Primary: Equatable, Sendable { case takeOver, handBack, handBackContinue }
    public enum Line: Equatable, Sendable { case watch, control, forceHint, controlMoved, continueInChat }
    public enum Overlay: Equatable, Sendable { case connecting, streamLost, controlMoved }

    /// desktop `agentScreenPhase` (`connection.ts:68-73`).
    public enum Phase: Equatable, Sendable { case watch, control, handingBack, other }

    public let card: Card?
    public let phase: Phase
    public let chip: Chip
    public let primary: Primary
    public let primaryEnabled: Bool
    /// Hand back (force), beside Take over while control is held elsewhere.
    public let showsForce: Bool
    public let forceEnabled: Bool
    public let reconnectEnabled: Bool
    /// The line under the stage; none before the first status (`pane.tsx:400`).
    public let line: Line?
    public let overlay: Overlay?
    /// The ink ring and the chip's filled dot (`pane.css:47,73`): input reaches the agent.
    public let inControl: Bool
    /// The phone's keyboard button: shown only while input is enabled.
    public let keyboard: Bool

    public init(_ state: AgentScreenSnapshot) {
        // Desktop `handbackRetry`: a confirmed release whose message is still
        // owed keeps "Hand back and continue" so the owner can retry it.
        let retry = state.problem == .continuationPending && state.canContinue
        if !retry, state.problem == .ownerOnly {
            card = .ownerOnly
        } else if !retry, state.problem == .unavailable {
            card = .unavailable
        } else if !retry, state.statusKnown, !state.running {
            card = .idle
        } else {
            card = nil
        }

        let phase: Phase = state.phase == .handingBack ? .handingBack
            : state.viewerHasControl ? .control
            : state.heldByHuman ? .other : .watch
        self.phase = phase
        chip = switch phase {
        case .control: .youControl
        case .handingBack: .handingBack
        case .other: .elsewhere
        case .watch: .agentUsing
        }

        let connecting = state.phase == .connecting
        if phase == .control || phase == .handingBack || retry {
            primary = retry || state.canContinue ? .handBackContinue : .handBack
            primaryEnabled = phase != .handingBack
            showsForce = false
        } else {
            primary = .takeOver
            primaryEnabled = !connecting && state.hasFrame && state.running
            showsForce = phase == .other
        }
        forceEnabled = phase != .handingBack
        reconnectEnabled = !connecting

        let moved = state.problem == .evicted || (state.problem == .controlMoved && state.hasFrame)
        if !state.statusKnown {
            line = nil
        } else if moved {
            line = .controlMoved
        } else {
            switch phase {
            case .other: line = .forceHint
            case .watch: line = .watch
            case .control, .handingBack:
                // A legacy encrypted chat cannot carry the continuation: this
                // phone only hands back, so say how the agent carries on.
                line = state.hasAsk && !state.continuationSupported ? .continueInChat : .control
            }
        }

        if state.hasFrame {
            overlay = nil
        } else if !connecting, state.problem == .streamLost {
            overlay = .streamLost
        } else if !connecting, state.problem == .controlMoved {
            overlay = .controlMoved
        } else {
            overlay = .connecting
        }
        inControl = state.inputEnabled
        keyboard = state.inputEnabled
    }
}

@available(macOS 14.0, *)
extension AgentScreenPresentation.Card {
    public var copyKey: AgentScreenCopyKey {
        switch self {
        case .ownerOnly: .ownerOnly
        case .unavailable: .unavailable
        case .idle: .idle
        }
    }
}

@available(macOS 14.0, *)
extension AgentScreenPresentation.Chip {
    public var copyKey: AgentScreenCopyKey {
        switch self {
        case .agentUsing: .agentUsing
        case .youControl: .youControl
        case .handingBack: .handingBack
        case .elsewhere: .elsewhere
        }
    }
}

@available(macOS 14.0, *)
extension AgentScreenPresentation.Primary {
    public var copyKey: AgentScreenCopyKey {
        switch self {
        case .takeOver: .takeOver
        case .handBack: .handBack
        case .handBackContinue: .handBackContinue
        }
    }
}

@available(macOS 14.0, *)
extension AgentScreenPresentation.Overlay {
    public var copyKey: AgentScreenCopyKey {
        switch self {
        case .connecting: .connecting
        case .streamLost: .streamLost
        case .controlMoved: .controlMoved
        }
    }
}

/// Touch to RFB pointer input over an aspect-fit framebuffer.
public enum AgentScreenPointer {
    /// The framebuffer pixel under `point` in a view of `size` drawing the
    /// frame aspect-fit and centred; nil in the letterbox.
    public static func pixel(at point: CGPoint, in size: CGSize, frameWidth: Int, frameHeight: Int)
        -> (x: UInt16, y: UInt16)? {
        guard frameWidth > 0, frameHeight > 0, size.width > 0, size.height > 0 else { return nil }
        let scale = min(size.width / CGFloat(frameWidth), size.height / CGFloat(frameHeight))
        let drawn = CGSize(width: CGFloat(frameWidth) * scale, height: CGFloat(frameHeight) * scale)
        let origin = CGPoint(x: (size.width - drawn.width) / 2, y: (size.height - drawn.height) / 2)
        let x = (point.x - origin.x) / scale
        let y = (point.y - origin.y) / scale
        guard x >= 0, y >= 0, x < CGFloat(frameWidth), y < CGFloat(frameHeight),
              frameWidth <= Int(UInt16.max), frameHeight <= Int(UInt16.max) else { return nil }
        return (UInt16(x), UInt16(y))
    }

    /// X11 keysyms for committed text. Compose diacritics where possible and
    /// send every remaining scalar in order, including within one grapheme.
    public static func keysyms(for text: String) -> [UInt32] {
        text.precomposedStringWithCanonicalMapping.flatMap { character -> [UInt32] in
            if let keysym = keysym(for: character) { return [keysym] }
            return character.unicodeScalars.compactMap(keysym(for:))
        }
    }

    /// X11 keysym for one character with a single key event representation.
    public static func keysym(for character: Character) -> UInt32? {
        switch character {
        case "\n", "\r", "\r\n": return 0xFF0D
        case "\t": return 0xFF09
        default:
            let scalars = character.unicodeScalars
            guard scalars.count == 1, let scalar = scalars.first else { return nil }
            return keysym(for: scalar)
        }
    }

    private static func keysym(for scalar: Unicode.Scalar) -> UInt32? {
        let value = scalar.value
        guard value >= 0x20, value != 0x7F else { return nil }
        return value <= 0xFF ? value : 0x0100_0000 + value
    }

    public static let backspace: UInt32 = 0xFF08
}
