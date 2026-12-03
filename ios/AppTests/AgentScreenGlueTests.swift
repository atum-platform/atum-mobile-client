import AtumChat
import AtumDesign
import AtumNativeAPI
import Darwin
import Observation
import SwiftUI
import UIKit
import XCTest
@testable import AtumMobile

/// W4-AG2: the app-side glue around the Screen page: the RGBX frame as an
/// image, the chat's "agent is working" signal for discovery, and the words.
@MainActor
final class AgentScreenGlueTests: XCTestCase {
    func testRGBXFrameBecomesAnOpaqueImageWithTheSamePixels() throws {
        // Two pixels: red, then blue; the X byte is ignored.
        let frame = AgentScreenFrame(width: 2, height: 1, pixels: Data([255, 0, 0, 7, 0, 0, 255, 9]))
        let image = try XCTUnwrap(AgentScreenImage.make(frame))
        XCTAssertEqual(image.width, 2)
        XCTAssertEqual(image.height, 1)
        XCTAssertEqual(image.alphaInfo, .noneSkipLast)
        let bytes = try XCTUnwrap(image.dataProvider?.data as Data?)
        XCTAssertEqual(Array(bytes.prefix(3)), [255, 0, 0])
        XCTAssertEqual(Array(bytes.dropFirst(4).prefix(3)), [0, 0, 255])
    }

    func testAMalformedFrameDrawsNothing() {
        XCTAssertNil(AgentScreenImage.make(AgentScreenFrame(width: 2, height: 2, pixels: Data(count: 4))))
        XCTAssertNil(AgentScreenImage.make(AgentScreenFrame(width: 0, height: 0, pixels: Data())))
    }

    func testTheTypingFooterMeansTheAgentIsWorking() {
        let message = ChatRow(item: ChatItem(id: "m", kind: .message, body: "hi"))
        XCTAssertFalse(ChatScreen.agentWorking([message]))
        let footer = ChatRow(item: ChatItem(id: "typing", kind: .typing(names: ["@atum:x"])))
        XCTAssertTrue(ChatScreen.agentWorking([message, footer]))
    }

    func testScreenWordsReadThePinAndThePendingTables() throws {
        let design = try LiveDesign()
        XCTAssertFalse(AgentScreenText.text(design, .agentUsing, name: "Atum").isEmpty)
        XCTAssertTrue(AgentScreenText.text(design, .watchLine, name: "Atum").contains("Atum"))
        XCTAssertFalse(AgentScreenText.pending(design, .keyboard).isEmpty)
        XCTAssertTrue(AgentScreenText.line(design, .continueInChat, name: "Atum").contains("Atum"))
        XCTAssertEqual(AgentScreenText.line(design, .forceHint, name: "Atum"),
                       AgentScreenText.text(design, .handBackForceHint))
    }

    func testKeyboardEntrySubmitsCompleteCommittedTextAndBackspace() {
        let keyboard = AgentScreenKeyCapture.KeyView()
        var keyBatches: [[UInt32]] = []
        keyboard.send = {
            keyBatches.append($0)
            return true
        }
        keyboard.insertText(String(repeating: "a", count: 17) + "e\u{323}\u{302}\u{1F44D}\u{1F3FD}")
        keyboard.deleteBackward()

        XCTAssertEqual(keyBatches, [
            Array(repeating: 0x61, count: 17) + [0x0100_1EC7, 0x0101_F44D, 0x0101_F3FD],
            [0xFF08],
        ])
    }

    #if DEBUG
    func testSameRoomScopeStopDismissesTheScreenAndRemovesWatch() async throws {
        try await withOpenScreen { screen, router, host in
            screen.stop()
            try await self.until("the stopped Screen to close and Watch to disappear") {
                screen.snapshot.phase == .idle && !router.hasActivePresentation
                    && host.presentedViewController == nil && self.watchButton(in: host) == nil
            }
            XCTAssertEqual(router.activeRoomID, Self.roomID)
        }
    }

    func testRouterReopeningCurrentRoomDismissesTheScreen() async throws {
        try await withOpenScreen { screen, router, host in
            router.open(roomId: Self.roomID)
            try await self.until("the reopened chat to dismiss the Screen and show Watch") {
                screen.snapshot.phase == .idle && host.presentedViewController == nil
                    && self.watchButton(in: host) != nil
            }
            XCTAssertFalse(router.hasActivePresentation)
            XCTAssertEqual(router.activeRoomID, Self.roomID)
        }
    }

    private static let roomID = "!agent:example.test"

    @Observable final class Dismissal {
        var request: UInt64 = 0
    }

    private struct RoutedChat: View {
        let store: LiveConversationStore
        let design: LiveDesign
        let router: Router
        let dismissal: Dismissal
        let entry: AgentScreenEntry

        var body: some View {
            NavigationStack {
                ChatScreen(store: store, design: design, dismissPresentationRequest: dismissal.request,
                           onPresentationChanged: router.presentationChanged, agentScreen: entry)
            }
            .atumDesign(design)
        }
    }

    private func withOpenScreen(
        _ check: (ScriptedAgentScreen, Router, UIHostingController<RoutedChat>) async throws -> Void
    ) async throws {
        let restoreAccessibility = try enableAccessibilityAutomation()
        defer { restoreAccessibility() }
        let design = try LiveDesign()
        let room = Self.roomID
        let user = "@agent:example.test"
        let context = RoomContext(kind: .assistant, ownUserID: "@owner:example.test", agentUserIDs: [user])
        let store = LiveConversationStore(info: ConversationRoomInfo(
            roomID: room, title: "Atum", context: context, knownNames: [user: "Atum"],
            catalogBotUserIDs: [], languageCode: design.locale))
        defer { store.close() }
        let source = ScriptedTimelineSource(script: ScriptedScript(
            name: room, title: "Atum", context: context,
            initial: [ChatItem(id: "hello", kind: .message, body: "Hello")],
            steps: [.init(at: 0.01, .typing([user]))], names: [user: "Atum"]))
        await store.attach(source: source)
        try await until("the scripted typing footer") { ChatScreen.agentWorking(store.snapshot.rows) }

        let screen = ScriptedAgentScreen(mode: .connecting)
        let router = Router()
        router.open(roomId: room)
        let dismissal = Dismissal()
        router.dismissPresentation = { dismissal.request &+= 1 }
        let host = UIHostingController(rootView: RoutedChat(
            store: store, design: design, router: router, dismissal: dismissal,
            entry: AgentScreenEntry(identity: .scripted(room)) { screen }))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previousKeyWindow?.makeKey()
        }
        window.layoutIfNeeded()
        host.view.layoutIfNeeded()

        try await until("Watch in the chat") { self.watchButton(in: host) != nil }
        let watch = try XCTUnwrap(watchButton(in: host))
        guard watch.accessibilityActivate() else {
            XCTFail("Watch could not be activated")
            return
        }
        try await until("the actual Screen presentation") {
            router.hasActivePresentation && screen.snapshot.phase == .connecting
                && host.presentedViewController != nil
        }
        try await check(screen, router, host)
    }

    private func watchButton(in host: UIHostingController<RoutedChat>) -> NSObject? {
        let label = host.rootView.design.text(AgentScreenCopyKey.watch)
        return watchButton(in: host.view, label: label)
    }

    private func watchButton(in root: NSObject, label: String) -> NSObject? {
        // The in-process SwiftUI accessibility nodes need not conform to
        // UIAccessibilityIdentification, even when XCUITest can see their IDs.
        if root.isAccessibilityElement, root.accessibilityTraits.contains(.button),
           root.accessibilityLabel == label {
            return root
        }
        let count = root.accessibilityElementCount()
        let children = root.accessibilityElements ?? (count > 0 && count != NSNotFound
            ? (0..<count).compactMap { root.accessibilityElement(at: $0) } : [])
        for case let child as NSObject in children {
            if let button = watchButton(in: child, label: label) { return button }
        }
        // Some containers expose virtual elements alongside UIKit subviews.
        let subviews = (root as? UIView)?.subviews ?? []
        for child in subviews where !children.contains(where: { ($0 as? UIView) === child }) {
            if let button = watchButton(in: child, label: label) { return button }
        }
        return nil
    }

    private func until(_ description: String, _ condition: () -> Bool,
                       file: StaticString = #filePath, line: UInt = #line) async throws {
        // The first hosted window in a cold hosted simulator can take longer than
        // 5 s to present (CI run 46856104380: the first window test timed out at
        // 11 s, the next one passed in 2 s). The wait ends as soon as the
        // condition holds, so a generous deadline costs nothing when it passes.
        let deadline = ContinuousClock.now + .seconds(30)
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        _ = try XCTUnwrap(condition() ? true : nil, "Timed out waiting for \(description)", file: file, line: line)
    }

    private func enableAccessibilityAutomation() throws -> () -> Void {
        let root = ProcessInfo.processInfo.environment["IPHONE_SIMULATOR_ROOT"] ?? ""
        let library = try XCTUnwrap(dlopen(root + "/usr/lib/libAccessibility.dylib", RTLD_LAZY | RTLD_LOCAL))
        guard let get = dlsym(library, "_AXSAutomationEnabled"), let set = dlsym(library, "_AXSSetAutomationEnabled") else {
            dlclose(library)
            throw XCTSkip("The runtime does not expose accessibility automation to the test host")
        }
        let initial = unsafeBitCast(get, to: (@convention(c) () -> Int32).self)()
        let setEnabled = unsafeBitCast(set, to: (@convention(c) (Int32) -> Void).self)
        setEnabled(1)
        return {
            setEnabled(initial)
            dlclose(library)
        }
    }
    #endif
}
