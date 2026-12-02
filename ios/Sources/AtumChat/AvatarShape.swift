import Foundation

/// Whose face an avatar is. The kind decides the frame (Atum Kit STYLE §5,
// Preserve user-visible identity, state and recovery behavior across connection changes.
/// apps (and companies and Store items, which are drawn as apps) are
/// squircles. The 2026-10-17 "one squircle everywhere" rule is retired.
public enum AvatarKind: Sendable, Equatable, CaseIterable {
    case atum
    case assistant
    case app
    case person
    case group

    /// A room member's face: an app is a squircle (Kit rule, STYLE §5),
    /// whether it chats 1:1 or sits in a group; an assistant and a person
    /// are circles.
    public static func member(isApp: Bool, isAssistant: Bool) -> AvatarKind {
        isApp ? .app : (isAssistant ? .assistant : .person)
    }
}

/// The two frames a face can have.
public enum AvatarFrame: Sendable, Equatable {
    case circle
    /// Apple's continuous-corner app-icon tile.
    case squircle
}

/// Where a face is drawn. Team Space draws every face as the app squircle
/// (Slack's look); everywhere else follows the kind.
public enum AvatarSurface: Sendable, Equatable {
    case personal
    case teamSpace
}

/// The one place that decides each kind's frame.
public enum AvatarShapePolicy {
    /// Corner radius over side for an app tile (`atum-kit-tokens.json` ›
    /// `phone.appIconCornerRatio`), drawn with `.continuous` corners.
    public static let appCornerRadiusRatio = 0.2237

    public static func frame(for kind: AvatarKind) -> AvatarFrame {
        kind == .app ? .squircle : .circle
    }

    /// Team Space (owner, 2026-12-01: "the avatars - let's make them squircle,
    /// not circle, just like slack ... same squircle we already have on the
    /// app"): inside Team Space every face wears the app squircle. Personal
    /// chats keep the Kit rule above.
    public static func frame(for kind: AvatarKind, surface: AvatarSurface) -> AvatarFrame {
        surface == .teamSpace ? .squircle : frame(for: kind)
    }

    public static func cornerRadius(for kind: AvatarKind, side: Double, surface: AvatarSurface) -> Double {
        switch frame(for: kind, surface: surface) {
        case .circle: side / 2
        case .squircle: side * appCornerRadiusRatio
        }
    }

    /// The corner radius for a face of `kind` drawn `side` points wide: half
    /// the side for a circle, the app-icon ratio for a squircle.
    public static func cornerRadius(for kind: AvatarKind, side: Double) -> Double {
        switch frame(for: kind) {
        case .circle: side / 2
        case .squircle: side * appCornerRadiusRatio
        }
    }
}
