import Foundation
import XCTest

final class WidgetsFoundationSmokeTests: XCTestCase {
    func testWidgetKindsAndSharedCaptureState() throws {
        XCTAssertEqual(ChatsWidget.kind, "com.atum.mobile.widget.chats")
        XCTAssertEqual(ChatWidget.kind, "com.atum.mobile.widget.chat")
        XCTAssertEqual(AskAtumIntent().target, .askAtum)

        let start = Date(timeIntervalSince1970: 100)
        let state = VoiceCaptureAttributes.ContentState(
            phase: .recording, startedAt: start, endsAt: start.addingTimeInterval(1_800)
        )
        let encoded = try JSONEncoder().encode(state)
        XCTAssertEqual(try JSONDecoder().decode(VoiceCaptureAttributes.ContentState.self, from: encoded), state)
    }
}
