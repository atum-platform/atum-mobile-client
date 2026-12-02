import XCTest
@testable import AtumChat

/// TOUCH2 (docs/plans/touch2-element-x.md): the swipe-to-reply rules and the
/// reaction picker's emoji filter.
final class SwipeToReplyTests: XCTestCase {
    func testTheSwipeIsOfferedOnlyWhereTheMenuOffersReply() {
        let answer = F.text("a", from: F.agent, "Kết quả")
        XCTAssertTrue(SwipeToReply.isAvailable(menuItems: MessageMenuRules.items(for: answer, in: .assistant)))
        XCTAssertTrue(SwipeToReply.isAvailable(menuItems: MessageMenuRules.items(for: F.mine("m", "Hỏi"), in: .person)))
        XCTAssertFalse(SwipeToReply.isAvailable(menuItems: MessageMenuRules.items(for: F.mine("m", "Hỏi Moon"),
                                                                                  in: .appBot)),
                       "a bot room offers no reply, so no swipe")
        XCTAssertFalse(SwipeToReply.isAvailable(menuItems: []))
    }

    func testOnlyARightwardMostlySidewaysPanStarts() {
        XCTAssertTrue(SwipeToReply.shouldBegin(velocityX: 300, velocityY: 40))
        XCTAssertFalse(SwipeToReply.shouldBegin(velocityX: 40, velocityY: 300), "a vertical scroll wins")
        XCTAssertFalse(SwipeToReply.shouldBegin(velocityX: 200, velocityY: -200), "a diagonal is not sideways")
        XCTAssertFalse(SwipeToReply.shouldBegin(velocityX: -300, velocityY: 0), "a leftward pan is not a reply")
        XCTAssertTrue(SwipeToReply.shouldBegin(velocityX: 0, velocityY: 0, translationX: 12, translationY: 2),
                      "no velocity yet: a rightward travel still starts the reply")
        XCTAssertFalse(SwipeToReply.shouldBegin(velocityX: 0, velocityY: 0, translationX: 2, translationY: 12),
                       "no velocity yet: a vertical travel is a scroll")
        XCTAssertFalse(SwipeToReply.shouldBegin(velocityX: 0, velocityY: 0), "no movement at all starts nothing")
        XCTAssertFalse(SwipeToReply.shouldBegin(velocityX: -300, velocityY: 0, translationX: 40, translationY: 0),
                       "a known velocity wins over travel")
    }

    func testTheLeadingEdgeStripBelongsToTheBackSwipe() {
        XCTAssertTrue(SwipeToReply.startsInBackSwipeEdge(x: 0))
        XCTAssertTrue(SwipeToReply.startsInBackSwipeEdge(x: 16), "a 1:1 bubble starts at the 16 pt margin")
        XCTAssertFalse(SwipeToReply.startsInBackSwipeEdge(x: 40))
    }

    func testTheBubbleEasesOutAndStopsAtTheMaximum() {
        XCTAssertEqual(SwipeToReply.offset(translationX: 0, translationY: 0), 0)
        XCTAssertEqual(SwipeToReply.offset(translationX: 30, translationY: 40), 0, "mostly vertical: no move")
        XCTAssertEqual(SwipeToReply.offset(translationX: -80, translationY: 0), 0)
        let small = SwipeToReply.offset(translationX: 50, translationY: 0)
        let large = SwipeToReply.offset(translationX: 500, translationY: 0)
        XCTAssertGreaterThan(small, 0)
        XCTAssertGreaterThan(large, small)
        XCTAssertLessThan(large - small, 500 - 50, "the bubble moves less than the finger")
        XCTAssertEqual(SwipeToReply.offset(translationX: 1000, translationY: 0), SwipeToReply.maxOffset, accuracy: 0.001)
        XCTAssertEqual(SwipeToReply.offset(translationX: 4000, translationY: 0), SwipeToReply.maxOffset, accuracy: 0.001)
    }

    func testAReplyNeedsTheBubblePastTheThreshold() {
        XCTAssertFalse(SwipeToReply.replies(offset: SwipeToReply.threshold))
        XCTAssertTrue(SwipeToReply.replies(offset: SwipeToReply.threshold + 1))
        // About 134 pt of finger travel brings the bubble to the threshold.
        XCTAssertFalse(SwipeToReply.replies(offset: SwipeToReply.offset(translationX: 120, translationY: 0)))
        XCTAssertTrue(SwipeToReply.replies(offset: SwipeToReply.offset(translationX: 150, translationY: 0)))
    }

    func testTheIconFadesInOverTheThreshold() {
        XCTAssertEqual(SwipeToReply.iconOpacity(offset: 0), 0)
        XCTAssertEqual(SwipeToReply.iconOpacity(offset: 25), 0.5, accuracy: 0.001)
        XCTAssertEqual(SwipeToReply.iconOpacity(offset: 90), 1)
    }

    func testTheTickFiresOncePerCrossingOut() {
        var tracker = SwipeToReply.Tracker()
        XCTAssertFalse(tracker.update(offset: 20))
        XCTAssertTrue(tracker.update(offset: 55), "crossing out ticks")
        XCTAssertFalse(tracker.update(offset: 70), "staying past it does not tick again")
        XCTAssertFalse(tracker.update(offset: 40), "coming back does not tick")
        XCTAssertTrue(tracker.update(offset: 60), "crossing out again ticks again")
        tracker.reset()
        XCTAssertFalse(tracker.pastThreshold)
    }

    // MARK: Reaction picker

    func testThePickerTakesTheLastEmojiAndIgnoresText() {
        XCTAssertEqual(EmojiReactionInput.reaction(in: "👍"), "👍")
        XCTAssertEqual(EmojiReactionInput.reaction(in: "a😂b"), "😂")
        XCTAssertEqual(EmojiReactionInput.reaction(in: "🎉👍🏽"), "👍🏽", "skin tone kept, last one wins")
        XCTAssertEqual(EmojiReactionInput.reaction(in: "❤️"), "❤️")
        XCTAssertEqual(EmojiReactionInput.reaction(in: "🇻🇳"), "🇻🇳")
        XCTAssertEqual(EmojiReactionInput.reaction(in: "1️⃣"), "1️⃣")
        XCTAssertNil(EmojiReactionInput.reaction(in: ""))
        XCTAssertNil(EmojiReactionInput.reaction(in: "chào 123 #*"))
        XCTAssertNil(EmojiReactionInput.reaction(in: "❤"), "a text-style heart is not picked from the emoji keyboard")
    }
}
