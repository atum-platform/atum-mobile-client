import AtumChat
import AtumNativeAPI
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
}
