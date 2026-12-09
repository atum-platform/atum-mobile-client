import XCTest
@testable import AtumChat

/// B10–B12: who is typing, where it shows, and the typing-out throttle.
final class TypingTests: XCTestCase {
    private let names = [F.agent: "Atum", F.friend: "Minh Anh", F.other: "Lan", F.me: "Tôi"]

    // MARK: TypingNames

    func testMyOwnUserIsDroppedWhateverTheSDKReports() {
        XCTAssertEqual(TypingNames.others([F.me], ownUserID: F.me), [])
        XCTAssertEqual(TypingNames.others([F.agent, F.me], ownUserID: F.me), [F.agent])
        XCTAssertEqual(TypingNames.displayNames([F.me, F.agent], ownUserID: F.me, kind: .assistant, roomTitle: "Atum",
                                                name: { self.names[$0] }),
                       ["Atum"])
    }

    func testOrderIsTheSDKsAndRepeatsAndEmptyIDsAreDropped() {
        XCTAssertEqual(TypingNames.others([F.friend, "", F.other, F.friend], ownUserID: F.me), [F.friend, F.other])
    }

    func testATyperWithoutAUsableNameIsLeftOutOfDisplayNames() {
        for kind in [RoomKind.person, .group] {
            let shown = TypingNames.displayNames([F.friend, "@nameless:example.test", F.other], ownUserID: F.me,
                                                 kind: kind, roomTitle: "Nhóm", name: { self.names[$0] })
            XCTAssertEqual(shown, ["Minh Anh", "Lan"], "\(kind)")
            XCTAssertEqual(TypingNames.displayNames([F.friend], ownUserID: F.me, kind: kind, roomTitle: "Nhóm",
                                                    name: { _ in "" }), [], "\(kind)")
        }
    }

    func testAnUnnamedAgentOrBotStillShowsTheDotsUnderTheRoomTitle() {
        for kind in [RoomKind.assistant, .appBot] {
            let names = TypingNames.displayNames([F.agent], ownUserID: F.me, kind: kind, roomTitle: "Moon",
                                                 name: { _ in nil })
            XCTAssertEqual(names, ["Moon"], "\(kind): before the profile lookup lands")
            let presentation = TypingNames.presentation(kind: kind, names: names)
            XCTAssertEqual(presentation, TypingPresentation(rowNames: ["Moon"], line: .nobody), "\(kind)")
            XCTAssertEqual(TypingNames.displayNames([F.agent, "@helper:example.test"], ownUserID: F.me, kind: kind,
                                                    roomTitle: "Moon", name: { _ in nil }), ["Moon"],
                           "\(kind): the title once")
            XCTAssertEqual(TypingNames.displayNames([F.agent], ownUserID: F.me, kind: kind, roomTitle: "Moon",
                                                    name: { self.names[$0] }), ["Atum"],
                           "\(kind): a known name wins")
            XCTAssertEqual(TypingNames.displayNames([F.me], ownUserID: F.me, kind: kind, roomTitle: "Moon",
                                                    name: { _ in nil }), [],
                           "\(kind): my own typing never shows")
        }
    }

    func testAccessibilityLineNamesUpToThreeThenSaysMany() {
        XCTAssertEqual(TypingNames.line([]), .nobody)
        XCTAssertEqual(TypingNames.line(["A"]), .names(["A"]))
        XCTAssertEqual(TypingNames.line(["A", "B", "C"]), .names(["A", "B", "C"]))
        XCTAssertEqual(TypingNames.line(["A", "B", "C", "D"]), .many)
    }

    func testEveryRoomKindRoutesNamesToTheFooter() {
        for kind in RoomKind.allCases {
            let presentation = TypingNames.presentation(kind: kind, names: ["Minh Anh"])
            XCTAssertEqual(presentation, TypingPresentation(rowNames: ["Minh Anh"], line: .nobody), "\(kind)")
        }
    }

    func testCompactVisibleNamesUsesOneSlotForOverflow() {
        for count in 0...3 {
            let names = Array(["A", "B", "C"].prefix(count))
            XCTAssertEqual(TypingNames.compactVisibleNames(names), names.joined(separator: ", "))
        }
        XCTAssertEqual(TypingNames.compactVisibleNames(["A", "B", "C", "D"]), "A, B +2")
        XCTAssertEqual(TypingNames.compactVisibleNames(["A", "B", "C"], maxVisible: 2), "A +2")
    }

    func testIncomingMessageClearsOnlyItsSenderAndAFreshTypingListCanRestoreThem() {
        var activity = RoomTypingActivity()
        activity.replace([F.friend, F.other], ownUserID: F.me, isJoined: true)
        activity.messageReceived(from: F.friend)
        XCTAssertEqual(activity.visibleUserIDs(ignoredUserIDs: [], isJoined: true), [F.other])
        activity.messageReceived(from: F.other)
        XCTAssertTrue(activity.visibleUserIDs(ignoredUserIDs: [], isJoined: true).isEmpty)
        activity.replace([F.friend], ownUserID: F.me, isJoined: true)
        XCTAssertEqual(activity.visibleUserIDs(ignoredUserIDs: [], isJoined: true), [F.friend])
    }

    func testRoomTypingGatesSelfIgnoredAndUnjoined() {
        var activity = RoomTypingActivity()
        activity.replace([F.me, F.friend, F.other], ownUserID: F.me, isJoined: true)
        XCTAssertEqual(activity.visibleUserIDs(ignoredUserIDs: [F.friend], isJoined: true), [F.other])
        XCTAssertTrue(activity.visibleUserIDs(ignoredUserIDs: nil, isJoined: true).isEmpty)
        XCTAssertTrue(activity.visibleUserIDs(ignoredUserIDs: [], isJoined: false).isEmpty)
        activity.replace([F.friend], ownUserID: F.me, isJoined: false)
        XCTAssertTrue(activity.visibleUserIDs(ignoredUserIDs: [], isJoined: true).isEmpty)
    }

    // MARK: TypingNoticePolicy

    func testAgentAndBotRoomsSendNothing() {
        for kind in [RoomKind.assistant, .appBot] {
            var policy = TypingNoticePolicy(kind: kind)
            XCTAssertEqual(policy.draftChanged("xin chào", now: 0), .none, "\(kind)")
            XCTAssertEqual(policy.sent(), .none)
            XCTAssertNil(policy.pauseDeadline)
        }
    }

    func testEditingSendsAtMostOneNoticeEveryThreeSeconds() {
        var policy = TypingNoticePolicy(kind: .person)
        XCTAssertEqual(policy.draftChanged("x", now: 10), .typing)
        XCTAssertEqual(policy.draftChanged("xi", now: 11), .none)
        XCTAssertEqual(policy.draftChanged("xin", now: 12.9), .none)
        XCTAssertEqual(policy.draftChanged("xin ", now: 13), .typing, "still typing after 3 s keeps it alive")
        XCTAssertEqual(policy.draftChanged("xin c", now: 14), .none)
        XCTAssertTrue(policy.isTyping)
    }

    func testAWhitespaceDraftIsEmptyAndClearingStops() {
        var policy = TypingNoticePolicy(kind: .group)
        XCTAssertEqual(policy.draftChanged("  \n", now: 0), .none, "nothing to stop yet")
        XCTAssertEqual(policy.draftChanged("a", now: 1), .typing)
        XCTAssertEqual(policy.draftChanged(" ", now: 2), .stopped)
        XCTAssertEqual(policy.draftChanged("", now: 3), .none, "stopped only once")
        XCTAssertEqual(policy.draftChanged("b", now: 3.5), .typing, "a new draft starts at once")
    }

    func testSendingAndLeavingStop() {
        var policy = TypingNoticePolicy(kind: .person)
        _ = policy.draftChanged("a", now: 0)
        XCTAssertEqual(policy.sent(), .stopped)
        XCTAssertEqual(policy.sent(), .none)
        _ = policy.draftChanged("b", now: 1)
        XCTAssertEqual(policy.left(), .stopped)
        XCTAssertEqual(policy.left(), .none)
    }

    func testASixSecondPauseStopsAndEachEditMovesTheDeadline() {
        var policy = TypingNoticePolicy(kind: .person)
        _ = policy.draftChanged("a", now: 0)
        XCTAssertEqual(policy.pauseDeadline, 6)
        _ = policy.draftChanged("ab", now: 2)
        XCTAssertEqual(policy.pauseDeadline, 8)
        XCTAssertEqual(policy.tick(now: 6), .none, "the last edit was at 2 s")
        XCTAssertEqual(policy.tick(now: 8), .stopped)
        XCTAssertNil(policy.pauseDeadline)
        XCTAssertEqual(policy.tick(now: 20), .none)
    }

    // MARK: Membership asked only for a notice (v1.0.12 S1)

    /// `room.membership()` is an SDK call per keystroke; the controller now
    /// asks it only when the policy has a notice to send.
    func testMembershipIsAskedOnlyWhenANoticeWouldGoOut() {
        var asked = 0
        let joined = { asked += 1; return true }
        for kind in [RoomKind.assistant, .appBot] {
            var policy = TypingNoticePolicy(kind: kind)
            XCTAssertEqual(policy.draftChanged("xin chào", now: 0, isJoined: joined), .none, "\(kind)")
        }
        XCTAssertEqual(asked, 0, "agent and bot rooms never ask")

        var policy = TypingNoticePolicy(kind: .person)
        XCTAssertEqual(policy.draftChanged("  ", now: 0, isJoined: joined), .none)
        XCTAssertEqual(asked, 0, "an empty draft with no notice out never asks")
        XCTAssertEqual(policy.draftChanged("x", now: 10, isJoined: joined), .typing)
        XCTAssertEqual(asked, 1)
        for (index, now) in [10.5, 11, 12, 12.9].enumerated() {
            XCTAssertEqual(policy.draftChanged(String(repeating: "x", count: index + 2), now: now, isJoined: joined),
                           .none)
        }
        XCTAssertEqual(asked, 1, "throttled keystrokes never ask")
        XCTAssertEqual(policy.pauseDeadline ?? 0, 18.9, accuracy: 1e-9, "but still move the pause")
        XCTAssertEqual(policy.draftChanged("xxxxxx", now: 13, isJoined: joined), .typing)
        XCTAssertEqual(asked, 2)
        XCTAssertEqual(policy.draftChanged("", now: 14, isJoined: joined), .stopped)
        XCTAssertEqual(asked, 3)
    }

    func testARoomNotJoinedSendsNothingAndLeavesThePolicyAsItWas() {
        var policy = TypingNoticePolicy(kind: .group)
        let before = policy
        XCTAssertEqual(policy.draftChanged("a", now: 1, isJoined: { false }), .none)
        XCTAssertEqual(policy, before)
        XCTAssertNil(policy.pauseDeadline)
        XCTAssertEqual(policy.draftChanged("a", now: 2, isJoined: { true }), .typing)
        let typing = policy
        XCTAssertEqual(policy.draftChanged("", now: 3, isJoined: { false }), .none, "no stop to a room left")
        XCTAssertEqual(policy, typing)
        XCTAssertTrue(policy.isTyping)
    }

    /// B10–B12 unchanged: in a joined room the reordered check gives the same
    /// calls and the same state as checking membership first.
    func testAJoinedRoomBehavesExactlyAsBefore() {
        let edits: [(String, TimeInterval)] = [("", 0), ("a", 1), ("ab", 2), ("abc", 4.1), (" ", 5), ("", 5.5),
                                               ("x", 6), ("xy", 6.2), ("xyz", 9.2), ("xyz!", 30)]
        for kind in RoomKind.allCases {
            var checkedFirst = TypingNoticePolicy(kind: kind)
            var checkedLast = TypingNoticePolicy(kind: kind)
            for (text, now) in edits {
                XCTAssertEqual(checkedLast.draftChanged(text, now: now, isJoined: { true }),
                               checkedFirst.draftChanged(text, now: now), "\(kind) \(text) \(now)")
                XCTAssertEqual(checkedLast, checkedFirst)
                XCTAssertEqual(checkedLast.tick(now: now), checkedFirst.tick(now: now))
            }
        }
    }
}

/// Desktop's `@keyframes atum-typing-dot`: 1.2 s, 160 ms stagger, resting
/// at 0.34 and peaking at 30 % of the cycle.
final class TypingDotsMotionTests: XCTestCase {
    private func assertFrame(_ frame: TypingDotsMotion.Frame, _ expected: TypingDotsMotion.Frame,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(frame.opacity, expected.opacity, accuracy: 0.0001, file: file, line: line)
        XCTAssertEqual(frame.offsetY, expected.offsetY, accuracy: 0.0001, file: file, line: line)
        XCTAssertEqual(frame.scale, expected.scale, accuracy: 0.0001, file: file, line: line)
    }

    func testFirstDotRestsAtTheCycleEdgesAndPeaksAtThirtyPercent() {
        assertFrame(TypingDotsMotion.frame(index: 0, at: 0), .resting)
        assertFrame(TypingDotsMotion.frame(index: 0, at: 0.36), .peak)
        assertFrame(TypingDotsMotion.frame(index: 0, at: 0.72), .resting)
        assertFrame(TypingDotsMotion.frame(index: 0, at: 1.0), .resting)
        assertFrame(TypingDotsMotion.frame(index: 0, at: 1.2 + 0.36), .peak)
    }

    func testLaterDotsTrailBy160Milliseconds() {
        assertFrame(TypingDotsMotion.frame(index: 1, at: 0.36 + 0.16), .peak)
        assertFrame(TypingDotsMotion.frame(index: 2, at: 0.36 + 0.32), .peak)
        // Before its delay the third dot is still at rest, as CSS draws it.
        assertFrame(TypingDotsMotion.frame(index: 2, at: 0.1), .resting)
    }

    func testRiseIsEasedAndBounded() {
        let quarter = TypingDotsMotion.frame(index: 0, at: 0.09)
        XCTAssertGreaterThan(quarter.opacity, TypingDotsMotion.Frame.resting.opacity)
        XCTAssertLessThan(quarter.opacity, 0.34 + (0.95 - 0.34) / 2, "ease-in starts slowly")
        for step in 0..<240 {
            let frame = TypingDotsMotion.frame(index: step % 3, at: Double(step) * 0.01)
            XCTAssertTrue((0.34...0.95).contains(frame.opacity))
            XCTAssertTrue((-2...0).contains(frame.offsetY))
            XCTAssertTrue((0.92...1).contains(frame.scale))
        }
    }

    func testReducedMotionHoldsStillAtDesktopOpacity() {
        assertFrame(.reducedMotion, TypingDotsMotion.Frame(opacity: 0.68, offsetY: 0, scale: 1))
    }
}
