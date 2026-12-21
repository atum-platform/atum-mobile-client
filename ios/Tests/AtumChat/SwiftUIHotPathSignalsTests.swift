import Foundation
import XCTest
@testable import AtumChat

final class SwiftUIHotPathSignalsTests: XCTestCase {
    // MARK: - HomeRosterOrderSignature

    func testHomeRosterOrderSignatureIsStableAcrossNonOrderReevaluations() {
        struct Row {
            let roomID: String
            var unread: Int
            var preview: String
        }
        let first = [
            Row(roomID: "!a:atum.chat", unread: 0, preview: "hi"),
            Row(roomID: "!b:atum.chat", unread: 3, preview: "hello"),
            Row(roomID: "!c:atum.chat", unread: 1, preview: "ping"),
        ]
        let updatedBody = [
            Row(roomID: "!a:atum.chat", unread: 5, preview: "new text"),
            Row(roomID: "!b:atum.chat", unread: 0, preview: "read"),
            Row(roomID: "!c:atum.chat", unread: 9, preview: "typing…"),
        ]

        let sig1 = HomeRosterOrderSignature(first, id: \.roomID)
        let sig2 = HomeRosterOrderSignature(updatedBody, id: \.roomID)
        let sigFromArray = HomeRosterOrderSignature(roomIDs: ["!a:atum.chat", "!b:atum.chat", "!c:atum.chat"])

        XCTAssertEqual(sig1, sig2)
        XCTAssertEqual(sig1, sigFromArray)
        XCTAssertEqual(sig1.count, 3)
    }

    func testHomeRosterOrderSignatureDetectsReorderAddRemoveAndBoundaries() {
        let base = HomeRosterOrderSignature(roomIDs: ["!a", "!b", "!c"])
        let reordered = HomeRosterOrderSignature(roomIDs: ["!a", "!c", "!b"])
        let added = HomeRosterOrderSignature(roomIDs: ["!a", "!b", "!c", "!d"])
        let removed = HomeRosterOrderSignature(roomIDs: ["!a", "!b"])
        let duplicated = HomeRosterOrderSignature(roomIDs: ["!a", "!b", "!c", "!c"])

        XCTAssertNotEqual(base, reordered)
        XCTAssertNotEqual(base, added)
        XCTAssertNotEqual(base, removed)
        XCTAssertNotEqual(base, duplicated)

        // Element boundaries must not collide across concatenation splits.
        let splitA = HomeRosterOrderSignature(roomIDs: ["ab", "c"])
        let splitB = HomeRosterOrderSignature(roomIDs: ["a", "bc"])
        XCTAssertNotEqual(splitA, splitB)

        XCTAssertEqual(HomeRosterOrderSignature(roomIDs: ["!\u{00E9}"]),
                       HomeRosterOrderSignature(roomIDs: ["!e\u{0301}"]))

        // Empty vs single empty string must differ.
        XCTAssertEqual(HomeRosterOrderSignature(roomIDs: []), .empty)
        XCTAssertNotEqual(HomeRosterOrderSignature.empty, HomeRosterOrderSignature(roomIDs: [""]))
    }

    // MARK: - WidgetRouteInput & PushValidationSignal

    func testWidgetRouteInputCoalescesSameFrameFieldsAndIgnoresInactiveSubstates() {
        let arrival = Date(timeIntervalSince1970: 1_700_000_000)
        let baseline = WidgetRouteInput(
            widgetArrival: arrival,
            isSceneActive: false,
            widgetGeneration: "gen-1",
            widgetRosterReady: false,
            chatListIsAuthoritative: false,
            chatListHoldExpired: false,
            pushRoutingReady: false,
            classificationRevision: 1
        )
        // Transitioning between `.inactive` and `.background` keeps `isSceneActive == false`.
        let stillInactive = WidgetRouteInput(
            widgetArrival: arrival,
            isSceneActive: false,
            widgetGeneration: "gen-1",
            widgetRosterReady: false,
            chatListIsAuthoritative: false,
            chatListHoldExpired: false,
            pushRoutingReady: false,
            classificationRevision: 1
        )
        XCTAssertEqual(baseline, stillInactive)

        // Each distinct input field produces a distinct signal value.
        XCTAssertNotEqual(baseline, WidgetRouteInput(
            widgetArrival: arrival.addingTimeInterval(1), isSceneActive: false, widgetGeneration: "gen-1",
            widgetRosterReady: false, chatListIsAuthoritative: false, chatListHoldExpired: false,
            pushRoutingReady: false, classificationRevision: 1
        ))
        XCTAssertNotEqual(baseline, WidgetRouteInput(
            widgetArrival: arrival, isSceneActive: true, widgetGeneration: "gen-1",
            widgetRosterReady: false, chatListIsAuthoritative: false, chatListHoldExpired: false,
            pushRoutingReady: false, classificationRevision: 1
        ))
        XCTAssertNotEqual(baseline, WidgetRouteInput(
            widgetArrival: arrival, isSceneActive: false, widgetGeneration: "gen-2",
            widgetRosterReady: false, chatListIsAuthoritative: false, chatListHoldExpired: false,
            pushRoutingReady: false, classificationRevision: 1
        ))
        XCTAssertNotEqual(baseline, WidgetRouteInput(
            widgetArrival: arrival, isSceneActive: false, widgetGeneration: "gen-1",
            widgetRosterReady: true, chatListIsAuthoritative: false, chatListHoldExpired: false,
            pushRoutingReady: false, classificationRevision: 1
        ))
        XCTAssertNotEqual(baseline, WidgetRouteInput(
            widgetArrival: arrival, isSceneActive: false, widgetGeneration: "gen-1",
            widgetRosterReady: false, chatListIsAuthoritative: true, chatListHoldExpired: false,
            pushRoutingReady: false, classificationRevision: 1
        ))
        XCTAssertNotEqual(baseline, WidgetRouteInput(
            widgetArrival: arrival, isSceneActive: false, widgetGeneration: "gen-1",
            widgetRosterReady: false, chatListIsAuthoritative: false, chatListHoldExpired: true,
            pushRoutingReady: false, classificationRevision: 1
        ))
        XCTAssertNotEqual(baseline, WidgetRouteInput(
            widgetArrival: arrival, isSceneActive: false, widgetGeneration: "gen-1",
            widgetRosterReady: false, chatListIsAuthoritative: false, chatListHoldExpired: false,
            pushRoutingReady: true, classificationRevision: 1
        ))
        XCTAssertNotEqual(baseline, WidgetRouteInput(
            widgetArrival: arrival, isSceneActive: false, widgetGeneration: "gen-1",
            widgetRosterReady: false, chatListIsAuthoritative: false, chatListHoldExpired: false,
            pushRoutingReady: false, classificationRevision: 2
        ))
    }

    func testPushValidationSignalPreparesOnlyOnRisingEdgeOfPushRoutingReady() {
        let initial = PushValidationSignal(pushRoutingReady: false, classificationRevision: 0)
        let ready = PushValidationSignal(pushRoutingReady: true, classificationRevision: 0)
        let revisionBumpWhileReady = PushValidationSignal(pushRoutingReady: true, classificationRevision: 1)
        let lostReady = PushValidationSignal(pushRoutingReady: false, classificationRevision: 1)

        XCTAssertTrue(ready.shouldPreparePushRoom(after: initial))
        XCTAssertTrue(revisionBumpWhileReady.shouldPreparePushRoom(after: initial))
        XCTAssertNotEqual(revisionBumpWhileReady, ready)
        XCTAssertNotEqual(lostReady, initial)
        XCTAssertFalse(revisionBumpWhileReady.shouldPreparePushRoom(after: ready))
        XCTAssertFalse(lostReady.shouldPreparePushRoom(after: revisionBumpWhileReady))
    }

    // MARK: - Composer Signals

    func testComposerFocusSignalFocusesOnlyOnTargetSetOrRequestBump() {
        let idle = ComposerFocusSignal(replyTarget: nil, editTarget: nil, storeFocusRequest: 0, mediaFocusRequest: 0)
        let replying = ComposerFocusSignal(replyTarget: "$e1", editTarget: nil, storeFocusRequest: 0, mediaFocusRequest: 0)
        let clearedReply = ComposerFocusSignal(replyTarget: nil, editTarget: nil, storeFocusRequest: 0, mediaFocusRequest: 0)
        let editing = ComposerFocusSignal(replyTarget: nil, editTarget: "$e2", storeFocusRequest: 0, mediaFocusRequest: 0)
        let starterBump = ComposerFocusSignal(replyTarget: nil, editTarget: nil, storeFocusRequest: 1, mediaFocusRequest: 0)
        let mediaBump = ComposerFocusSignal(replyTarget: nil, editTarget: nil, storeFocusRequest: 1, mediaFocusRequest: 1)

        let otherReply = ComposerFocusSignal(replyTarget: "$e3", editTarget: nil, storeFocusRequest: 0, mediaFocusRequest: 0)
        let otherEdit = ComposerFocusSignal(replyTarget: nil, editTarget: "$e4", storeFocusRequest: 0, mediaFocusRequest: 0)
        XCTAssertTrue(otherReply.shouldFocus(after: replying))
        XCTAssertTrue(otherEdit.shouldFocus(after: editing))
        XCTAssertTrue(idle.shouldFocus(after: mediaBump))
        XCTAssertFalse(idle.shouldFocus(after: idle))
        XCTAssertTrue(replying.shouldFocus(after: idle))
        XCTAssertFalse(clearedReply.shouldFocus(after: replying))
        XCTAssertTrue(editing.shouldFocus(after: clearedReply))
        XCTAssertFalse(clearedReply.shouldFocus(after: editing))
        XCTAssertTrue(starterBump.shouldFocus(after: clearedReply))
        XCTAssertTrue(mediaBump.shouldFocus(after: starterBump))
    }

    func testComposerWidgetFocusSignalRequiresActiveSceneAndAction() {
        let waiting = ComposerWidgetFocusSignal(action: "focus", isSceneActive: false)
        let active = ComposerWidgetFocusSignal(action: "focus", isSceneActive: true)
        XCTAssertNotEqual(waiting, active)
        XCTAssertNotEqual(active, ComposerWidgetFocusSignal(action: "next", isSceneActive: true))
        XCTAssertFalse(ComposerWidgetFocusSignal<String>(action: nil, isSceneActive: true).shouldAttemptFocus)
        XCTAssertFalse(ComposerWidgetFocusSignal<String>(action: "focus", isSceneActive: false).shouldAttemptFocus)
        XCTAssertTrue(ComposerWidgetFocusSignal<String>(action: "focus", isSceneActive: true).shouldAttemptFocus)
    }

    func testComposerModelLifecycleTransitionsPreserveScopeConsentAndVisibilitySemantics() {
        let mountedVisible = ComposerModelLifecycleInput(workHoldKey: "acct\u{0}agentA", isVisible: true, aiConsentAllowed: true)
        let mountEffects = ComposerModelLifecycleInput.transition(from: nil, to: mountedVisible)
        XCTAssertEqual(mountEffects, .init(resetScope: false, revokeConsent: false, releaseRetryInterest: false))

        let mountedBlocked = ComposerModelLifecycleInput(workHoldKey: "acct\u{0}agentA", isVisible: true, aiConsentAllowed: false)
        let blockedEffects = ComposerModelLifecycleInput.transition(from: nil, to: mountedBlocked)
        XCTAssertEqual(blockedEffects, .init(resetScope: false, revokeConsent: true, releaseRetryInterest: true))

        let switchedScope = ComposerModelLifecycleInput(workHoldKey: "acct\u{0}agentB", isVisible: true, aiConsentAllowed: true)
        let switchEffects = ComposerModelLifecycleInput.transition(from: mountedVisible, to: switchedScope)
        XCTAssertEqual(switchEffects, .init(resetScope: true, revokeConsent: false, releaseRetryInterest: true))

        let hidden = ComposerModelLifecycleInput(workHoldKey: "acct\u{0}agentB", isVisible: false, aiConsentAllowed: true)
        let hideEffects = ComposerModelLifecycleInput.transition(from: switchedScope, to: hidden)
        XCTAssertEqual(hideEffects, .init(resetScope: false, revokeConsent: false, releaseRetryInterest: true))

        let reshown = ComposerModelLifecycleInput(workHoldKey: "acct\u{0}agentB", isVisible: true, aiConsentAllowed: true)
        let reshowEffects = ComposerModelLifecycleInput.transition(from: hidden, to: reshown)
        XCTAssertEqual(reshowEffects, .init(resetScope: false, revokeConsent: false, releaseRetryInterest: false))

        let consentRevoked = ComposerModelLifecycleInput(workHoldKey: "acct\u{0}agentB", isVisible: true, aiConsentAllowed: false)
        let revokeEffects = ComposerModelLifecycleInput.transition(from: reshown, to: consentRevoked)
        XCTAssertEqual(revokeEffects, .init(resetScope: false, revokeConsent: true, releaseRetryInterest: true))

        // SwiftUI must re-run the read task on grant without a new grace
        // deadline, even when the chip never left the foreground.
        XCTAssertEqual(consentRevoked.workHoldKey, reshown.workHoldKey)
        XCTAssertNotEqual(consentRevoked.readKey, reshown.readKey)
        XCTAssertNotEqual(mountedVisible.readKey, switchedScope.readKey)
        XCTAssertEqual(hidden.readKey, reshown.readKey)

        // Simultaneous account switch + consent revocation coalesces into one transition with no read.
        let switchAndRevoke = ComposerModelLifecycleInput(workHoldKey: "acct2\u{0}agentC", isVisible: true, aiConsentAllowed: false)
        let combinedEffects = ComposerModelLifecycleInput.transition(from: mountedVisible, to: switchAndRevoke)
        XCTAssertEqual(combinedEffects, .init(resetScope: true, revokeConsent: true, releaseRetryInterest: true))
    }

    func testComposerModelChipProbeSnapshotEmitsExactDiffLines() {
        let initial = ComposerModelChipProbeSnapshot(held: true, label: "Model", visibleName: nil)
        XCTAssertEqual(
            ComposerModelChipProbeSnapshot.diffLines(from: nil, to: initial),
            ["chip.startup held", "chip.label Model"]
        )

        let released = ComposerModelChipProbeSnapshot(held: false, label: "Claude Sonnet", visibleName: "Sonnet")
        XCTAssertEqual(
            ComposerModelChipProbeSnapshot.diffLines(from: initial, to: released),
            ["chip.startup released", "chip.label Claude Sonnet", "chip.name Sonnet"]
        )

        // Identical snapshot emits nothing.
        XCTAssertEqual(
            ComposerModelChipProbeSnapshot.diffLines(from: released, to: released),
            []
        )

        // Changing only visibleName emits only `chip.name`.
        let renamed = ComposerModelChipProbeSnapshot(held: false, label: "Claude Sonnet", visibleName: "Sonnet 5.5")
        XCTAssertEqual(
            ComposerModelChipProbeSnapshot.diffLines(from: released, to: renamed),
            ["chip.name Sonnet 5.5"]
        )

        let unnamed = ComposerModelChipProbeSnapshot(held: false, label: released.label, visibleName: nil)
        XCTAssertEqual(ComposerModelChipProbeSnapshot.diffLines(from: renamed, to: unnamed), [])
        XCTAssertEqual(ComposerModelChipProbeSnapshot.diffLines(from: unnamed, to: released), ["chip.name Sonnet"])
        XCTAssertEqual(ComposerModelChipProbeSnapshot.diffLines(from: nil, to: released),
                       ["chip.startup released", "chip.label Claude Sonnet", "chip.name Sonnet"])
    }
}
