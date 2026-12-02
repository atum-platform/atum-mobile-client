import Foundation

/// TOUCH2 (docs/plans/touch2-element-x.md, spec S1–S5): swipe a message to
/// the right to reply, with the numbers Element X uses. The bubble follows
/// the finger, but it slows down the farther it goes and stops at
/// `maxOffset`. Once it passes `threshold`, a heavy tick fires. Lifting the
/// finger past that point replies. Either way, the bubble springs back.
///
/// The app's recognizer applies these rules. A swipe starts only when the
/// finger moves to the right and more sideways than up or down, so a vertical
/// scroll always wins. A touch that lands in the leading `backSwipeEdge`
/// strip is left to the system's back swipe. Only behaviour is matched; no
/// Element X code is used.
public enum SwipeToReply {
    /// How far the bubble must travel before lifting the finger replies.
    public static let threshold: Double = 50
    /// The farthest the bubble travels, however far the finger goes.
    public static let maxOffset: Double = 100
    /// The finger travel over which the bubble eases out to `maxOffset`.
    public static let fingerRange: Double = 1000
    /// A touch that starts this close to the screen's leading edge (window
    /// coordinates) belongs to the navigation back swipe, never to a reply.
    public static let backSwipeEdge: Double = 24

    /// Whether a row can be swiped at all: only where its menu offers
    /// "Trả lời" (`MessageMenuRules.items`), so the swipe and the menu always
    /// agree on what can be replied to.
    public static func isAvailable(menuItems: [MessageMenuItem]) -> Bool {
        menuItems.contains(.reply)
    }

    /// Whether a pan may start: it moves to the right, and more sideways than
    /// up or down. The direction comes from the velocity; when UIKit has no
    /// velocity yet (a slow start, or a synthesized drag), it comes from the
    /// finger's travel so far. Without that fallback the pan fails, and the
    /// iOS 26 content back swipe, which waits for it, closes the chat.
    public static func shouldBegin(velocityX: Double, velocityY: Double,
                                   translationX: Double = 0, translationY: Double = 0) -> Bool {
        if velocityX != 0 || velocityY != 0 {
            return velocityX > 0 && abs(velocityX) > abs(velocityY)
        }
        return translationX > 0 && translationX > abs(translationY)
    }

    /// Whether a touch at `x` (window points from the leading edge) starts
    /// in the system back swipe's strip.
    public static func startsInBackSwipeEdge(x: Double) -> Bool {
        x < backSwipeEdge
    }

    /// The bubble's offset for the finger's translation. It stays at zero
    /// while the finger moves more vertically than sideways. Otherwise the
    /// finger's travel, up to `fingerRange`, eases out on a quarter circle up
    /// to `maxOffset`.
    public static func offset(translationX: Double, translationY: Double) -> Double {
        guard translationX > abs(translationY) else { return 0 }
        let progress = min(translationX, fingerRange) / fingerRange
        let remaining = 1 - progress
        return (1 - remaining * remaining).squareRoot() * maxOffset
    }

    /// Whether lifting the finger at `offset` replies.
    public static func replies(offset: Double) -> Bool {
        offset > threshold
    }

    /// The reply icon fades in over the first `threshold` points of travel.
    public static func iconOpacity(offset: Double) -> Double {
        min(1, max(0, offset / threshold))
    }

    /// Tracks crossings of `threshold` during one swipe. The tick fires once
    /// each time the bubble passes the threshold going out. Coming back under
    /// it re-arms the tick.
    public struct Tracker: Equatable, Sendable {
        public private(set) var pastThreshold = false

        public init() {}

        /// Feeds the latest offset. Returns true when the haptic should fire now.
        public mutating func update(offset: Double) -> Bool {
            let past = SwipeToReply.replies(offset: offset)
            defer { pastThreshold = past }
            return past && !pastThreshold
        }

        public mutating func reset() {
            pastThreshold = false
        }
    }
}

/// TOUCH2 (spec R1–R4): what the reaction picker takes from the system emoji
/// keyboard. Only an emoji is a reaction; letters, digits and spaces typed
/// from another keyboard are ignored.
public enum EmojiReactionInput {
    /// The last emoji in `text`, if any: the one just picked.
    public static func reaction(in text: String) -> String? {
        text.reversed().first(where: isEmoji).map(String.init)
    }

    /// Whether `character` is an emoji a person would pick: one shown as an
    /// emoji by default (😀, flags, skin-tone sequences), or a text-default
    /// symbol made an emoji by U+FE0F or a keycap (❤️, 1️⃣). A bare digit,
    /// `#` or `*` is not one, even though Unicode marks it as emoji-capable.
    public static func isEmoji(_ character: Character) -> Bool {
        let scalars = character.unicodeScalars
        guard let first = scalars.first else { return false }
        if first.properties.isEmojiPresentation { return true }
        guard first.properties.isEmoji, scalars.count > 1 else { return false }
        return scalars.contains { $0.value == 0xFE0F || $0.value == 0x20E3 }
    }
}
