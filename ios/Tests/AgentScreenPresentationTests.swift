import AtumChat
import AtumNativeAPI
import XCTest

/// W4-AG2: the page's mapping of engine state onto desktop's Screen pane
/// (`src/matrix/agent-screen/pane.tsx`, `connection.ts`), and touch/key input.
@available(macOS 14.0, *)
final class AgentScreenPresentationTests: XCTestCase {
    private func page(_ snapshot: AgentScreenSnapshot) -> AgentScreenPresentation {
        AgentScreenPresentation(snapshot)
    }

    private let watching = AgentScreenSnapshot(phase: .watching, statusKnown: true, running: true, hasFrame: true,
                                               hasAsk: true)
    private let controlling = AgentScreenSnapshot(phase: .controlling, statusKnown: true, running: true,
                                                  heldByHuman: true, viewerHasControl: true, hasFrame: true,
                                                  inputEnabled: true, canContinue: true, hasAsk: true)

    func testWholePaneStates() {
        XCTAssertEqual(page(.init(phase: .idle, problem: .ownerOnly, statusKnown: false)).card, .ownerOnly)
        XCTAssertEqual(page(.init(phase: .idle, problem: .unavailable, statusKnown: false)).card, .unavailable)
        XCTAssertEqual(page(.init(phase: .idle, statusKnown: true, running: false)).card, .idle)
        XCTAssertNil(page(watching).card)
        XCTAssertEqual(AgentScreenPresentation.Card.idle.copyKey, .idle)
        XCTAssertEqual(AgentScreenPresentation.Card.ownerOnly.copyKey, .ownerOnly)
    }

    func testBeforeTheFirstStatusTheStageSaysConnectingAndNoLine() {
        let first = page(.init(phase: .idle, statusKnown: false))
        XCTAssertNil(first.card)
        XCTAssertEqual(first.chip, .agentUsing)
        XCTAssertEqual(first.overlay, .connecting)
        XCTAssertNil(first.line)
        XCTAssertEqual(first.primary, .takeOver)
        XCTAssertFalse(first.primaryEnabled, "Take over needs a viewer")
    }

    func testWatchingOffersTakeOverAndReconnect() {
        let watch = page(watching)
        XCTAssertEqual(watch.chip, .agentUsing)
        XCTAssertEqual(watch.primary, .takeOver)
        XCTAssertTrue(watch.primaryEnabled)
        XCTAssertFalse(watch.showsForce)
        XCTAssertTrue(watch.reconnectEnabled)
        XCTAssertEqual(watch.line, .watch)
        XCTAssertNil(watch.overlay)
        XCTAssertFalse(watch.inControl)
        XCTAssertFalse(watch.keyboard)
    }

    func testInControlHandsBackAndContinuesOnlyWithAnAsk() {
        let control = page(controlling)
        XCTAssertEqual(control.phase, .control)
        XCTAssertEqual(control.chip, .youControl)
        XCTAssertEqual(control.primary, .handBackContinue)
        XCTAssertTrue(control.primaryEnabled)
        XCTAssertEqual(control.line, .control)
        XCTAssertTrue(control.inControl)
        XCTAssertTrue(control.keyboard)

        var noAsk = controlling
        noAsk.canContinue = false
        noAsk.hasAsk = false
        XCTAssertEqual(page(noAsk).primary, .handBack)
        XCTAssertEqual(page(noAsk).line, .control)
    }

    func testLegacyEncryptedRoomHandsBackPlainlyAndSaysHowToContinue() {
        var legacy = controlling
        legacy.canContinue = false
        legacy.continuationSupported = false
        let control = page(legacy)
        XCTAssertEqual(control.primary, .handBack)
        XCTAssertEqual(control.line, .continueInChat)
        XCTAssertEqual(control.chip, .youControl)
    }

    func testHandingBackDisablesTheButtonAndDropsInput() {
        var state = controlling
        state.phase = .handingBack
        state.inputEnabled = false
        let handing = page(state)
        XCTAssertEqual(handing.chip, .handingBack)
        XCTAssertEqual(handing.phase, .handingBack)
        XCTAssertEqual(handing.primary, .handBackContinue)
        XCTAssertFalse(handing.primaryEnabled)
        XCTAssertEqual(handing.line, .control)
        XCTAssertFalse(handing.inControl)
    }

    func testControlElsewhereOffersForceAndTakeOver() {
        var state = watching
        state.heldByHuman = true
        let other = page(state)
        XCTAssertEqual(other.chip, .elsewhere)
        XCTAssertTrue(other.showsForce)
        XCTAssertTrue(other.forceEnabled)
        XCTAssertEqual(other.primary, .takeOver)
        XCTAssertEqual(other.line, .forceHint)
    }

    func testEvictionReadsControlMoved() {
        var state = watching
        state.heldByHuman = true
        state.problem = .evicted
        state.hasFrame = false
        state.phase = .connecting
        let moved = page(state)
        XCTAssertEqual(moved.chip, .elsewhere, "desktop: an evicted pane's status says a human holds control")
        XCTAssertEqual(moved.line, .controlMoved)
        XCTAssertEqual(moved.overlay, .connecting, "it re-attaches in watch mode")
        XCTAssertFalse(moved.reconnectEnabled)
    }

    func testStreamFailuresShowTheOverlayWithReconnect() {
        let lost = page(.init(phase: .idle, problem: .streamLost, statusKnown: true, running: true))
        XCTAssertEqual(lost.overlay, .streamLost)
        XCTAssertTrue(lost.reconnectEnabled)
        let moved = page(.init(phase: .idle, problem: .controlMoved, statusKnown: true, running: true))
        XCTAssertEqual(moved.overlay, .controlMoved)
        XCTAssertEqual(moved.line, .watch, "the line under a dropped stream stays the watch line")
        var live = watching
        live.problem = .controlMoved
        XCTAssertNil(page(live).overlay)
        XCTAssertEqual(page(live).line, .controlMoved)
    }

    func testPendingContinuationKeepsHandBackAndContinueForTheRetry() {
        let retry = page(.init(phase: .watching, problem: .continuationPending, statusKnown: true, running: true,
                               hasFrame: true, canContinue: true, hasAsk: true))
        XCTAssertNil(retry.card)
        XCTAssertEqual(retry.primary, .handBackContinue)
        XCTAssertTrue(retry.primaryEnabled)
        XCTAssertEqual(retry.chip, .agentUsing)
    }

    func testCopyKeysAreTheWave4mExport() {
        XCTAssertEqual(AgentScreenPresentation.Chip.agentUsing.copyKey.exportKey,
                       "shared.matrix-agent-screen-copy.copy.agentUsing")
        XCTAssertEqual(AgentScreenPresentation.Primary.handBackContinue.copyKey, .handBackContinue)
        XCTAssertEqual(AgentScreenPresentation.Overlay.streamLost.copyKey, .streamLost)
        XCTAssertEqual(AgentScreenPresentation.Overlay.connecting.copyKey, .connecting)
    }

    func testTouchMapsThroughTheAspectFitFrame() throws {
        // 1280×800 in a 390×400 stage: 390 wide, 243.75 tall, centred.
        let size = CGSize(width: 390, height: 400)
        let top = (400 - 243.75) / 2
        let origin = try XCTUnwrap(AgentScreenPointer.pixel(at: CGPoint(x: 0, y: top), in: size,
                                                            frameWidth: 1280, frameHeight: 800))
        XCTAssertEqual(origin.x, 0)
        XCTAssertEqual(origin.y, 0)
        let middle = try XCTUnwrap(AgentScreenPointer.pixel(at: CGPoint(x: 195, y: 200), in: size,
                                                            frameWidth: 1280, frameHeight: 800))
        XCTAssertEqual(middle.x, 640)
        XCTAssertEqual(middle.y, 400)
        XCTAssertNil(AgentScreenPointer.pixel(at: CGPoint(x: 195, y: 10), in: size, frameWidth: 1280, frameHeight: 800),
                     "the letterbox is not the screen")
        XCTAssertNil(AgentScreenPointer.pixel(at: CGPoint(x: 390, y: 200), in: size, frameWidth: 1280, frameHeight: 800))
        XCTAssertNil(AgentScreenPointer.pixel(at: .zero, in: .zero, frameWidth: 1280, frameHeight: 800))
    }

    func testTypedCharactersBecomeX11Keysyms() {
        XCTAssertEqual(AgentScreenPointer.keysym(for: "a"), 0x61)
        XCTAssertEqual(AgentScreenPointer.keysym(for: "7"), 0x37)
        XCTAssertEqual(AgentScreenPointer.keysym(for: "\u{E9}"), 0xE9)
        XCTAssertEqual(AgentScreenPointer.keysym(for: "\u{1EC7}"), 0x0100_1EC7)
        XCTAssertEqual(AgentScreenPointer.keysym(for: "\n"), 0xFF0D)
        XCTAssertEqual(AgentScreenPointer.keysym(for: "\t"), 0xFF09)
        XCTAssertNil(AgentScreenPointer.keysym(for: "\u{1F44D}\u{1F3FD}"), "a multi-scalar character has no single keysym")
        XCTAssertEqual(AgentScreenPointer.backspace, 0xFF08)
    }
}
