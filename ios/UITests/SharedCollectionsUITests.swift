import AtumChat
import XCTest

/// The chat info sheet's Shared section on synthetic rows
/// (`-AtumScriptedShared <mode>`, `ScriptedSharedCollectionSource`):
/// previews, See all, the photo viewer, and the honest empty, partial,
/// failed → retry and offline states.
final class SharedCollectionsUITests: TranscriptUITestCase {
    @MainActor
    private func openInfo(_ scenario: ScriptedScenario, mode: String,
                          extra: [String] = []) -> XCUIApplication {
        let app = launchChat(scenario.rawValue, extra: ["-AtumScriptedShared", mode] + extra)
        let title = element(app, "chat.title")
        XCTAssertTrue(title.waitForExistence(timeout: 15))
        title.tap()
        XCTAssertTrue(element(app, "info.sheet").waitForExistence(timeout: 5))
        return app
    }

    /// Bring the target clear of the bar and bottom edge before tapping or
    /// capturing it. `above` gives the search direction for an unloaded row.
    @MainActor
    private func reveal(_ target: XCUIElement, in container: XCUIElement, of app: XCUIApplication,
                        above: Bool = false,
                        file: StaticString = #filePath, line: UInt = #line) {
        let window = app.windows.firstMatch.frame
        let maxDrags = above ? 16 : 10
        var previousFrame: CGRect?
        var previousViewport: CGRect?
        for attempt in 0...maxDrags {
            guard container.exists else { break }
            let containerFrame = container.frame
            let viewport = containerFrame.intersection(window)
            guard !viewport.isEmpty else { break }

            let top = max(window.minY + 160, viewport.minY + 64)
            let bottom = min(window.maxY - 140, viewport.maxY - 16)
            let center = (top + bottom) / 2
            let frame = target.exists ? target.frame : .zero
            if !frame.isEmpty {
                let clear = frame.minY > top && frame.maxY < bottom
                // At the scroll limit, Load more can sit near the bottom edge.
                let settled = frame == previousFrame && viewport == previousViewport && viewport.contains(frame)
                if (clear || settled) && target.isHittable { return }
            }

            guard attempt < maxDrags else { break }
            previousFrame = frame
            previousViewport = viewport

            // A full swipe can move the row past both margins. Use its frame
            // to close the gap and keep the gesture in the scroll view gutter.
            let offset = frame.isEmpty ? (above ? 1 : -1) : center - frame.midY
            let maxTravel = min(220, viewport.height * (offset > 0 ? 0.24 : 0.4))
            let travel = frame.isEmpty ? maxTravel : min(maxTravel, max(48, abs(offset)))
            let start = container.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: viewport.minX - containerFrame.minX + 8,
                                     dy: viewport.midY - containerFrame.minY))
            let end = start.withOffset(CGVector(dx: 0, dy: offset > 0 ? travel : -travel))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        XCTFail("not revealed: \(target) in \(container)", file: file, line: line)
    }

    /// Rows of one kind: `info.shared-file.$shared-files-<n>`, not their Share buttons.
    @MainActor
    private func count(_ app: XCUIApplication, prefix: String) -> Int {
        let pattern = NSRegularExpression.escapedPattern(for: prefix) + "[0-9]+"
        return app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier MATCHES %@", pattern)).count
    }

    @MainActor
    func testPersonPreviewSeeAllAndPhotoViewer() {
        let app = openInfo(.chatPeople, mode: "ready")
        let list = panelList(app)
        let media = element(app, "info.shared-media.$shared-media-1")
        reveal(media, in: list, of: app)
        XCTAssertEqual(count(app, prefix: "info.shared-media.$shared-media-"), 6)
        keepScreenshot("shared-preview-media", of: app)

        let file = element(app, "info.shared-file.$shared-files-1")
        reveal(file, in: list, of: app)
        XCTAssertEqual(count(app, prefix: "info.shared-file.$shared-files-"), 3)
        reveal(element(app, "info.shared-link.$shared-links-3"), in: list, of: app)
        XCTAssertFalse(element(app, "info.shared-link.$shared-links-4").exists, "a preview holds three links")
        keepScreenshot("shared-preview-files-links", of: app)

        let seeAll = element(app, "info.shared-media.see-all")
        reveal(seeAll, in: list, of: app, above: true)
        seeAll.tap()
        let page = element(app, "info.shared-page.media")
        XCTAssertTrue(page.waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "info.shared-media.$shared-media-12").waitForExistence(timeout: 5))
        keepScreenshot("shared-all-media", of: app)

        let loadMore = element(app, "info.shared-media.load-more")
        reveal(loadMore, in: page, of: app)
        loadMore.tap()
        let last = element(app, "info.shared-media.$shared-media-36")
        reveal(last, in: page, of: app)
        XCTAssertFalse(element(app, "info.shared-media.load-more").exists, "the room start ends Load more")

        last.tap()
        XCTAssertTrue(element(app, AccessibilityID.mediaViewer).waitForExistence(timeout: 5))
        keepScreenshot("shared-viewer", of: app)
    }

    @MainActor
    func testGroupEmptyClaimsNothingShared() {
        let app = openInfo(.chatMedia, mode: "empty")
        let empty = element(app, "info.shared-links.empty")
        reveal(empty, in: panelList(app), of: app)
        XCTAssertTrue(element(app, "info.shared-media.empty").exists)
        XCTAssertTrue(element(app, "info.shared-files.empty").exists)
        XCTAssertFalse(element(app, "info.shared-media.see-all").exists)
        keepScreenshot("shared-empty", of: app)
    }

    @MainActor
    func testPartialOffersMoreInsteadOfEmpty() {
        let app = openInfo(.chatPeople, mode: "partial")
        let list = panelList(app)
        let more = element(app, "info.shared-links.load-more")
        reveal(more, in: list, of: app)
        XCTAssertFalse(element(app, "info.shared-links.empty").exists, "partial is never the empty line")
        keepScreenshot("shared-partial", of: app)
        let seeAll = element(app, "info.shared-files.see-all")
        reveal(seeAll, in: list, of: app, above: true)
        seeAll.tap()
        XCTAssertTrue(element(app, "info.shared-page.files").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "info.shared-files.load-more").waitForExistence(timeout: 5))
        keepScreenshot("shared-partial-files-page", of: app)
    }

    @MainActor
    func testFailedReadRetriesIntoRows() {
        let app = openInfo(.chatPeople, mode: "failed")
        let retry = element(app, "info.shared-files.retry")
        reveal(retry, in: panelList(app), of: app)
        keepScreenshot("shared-failed", of: app)
        retry.tap()
        XCTAssertTrue(element(app, "info.shared-file.$shared-files-1").waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "info.shared-files.retry").exists)
    }

    @MainActor
    func testOfflineKeepsCachedRows() {
        let app = openInfo(.chatPeople, mode: "offline")
        let offline = element(app, "info.shared-media.offline")
        reveal(offline, in: panelList(app), of: app)
        XCTAssertTrue(element(app, "info.shared-media.$shared-media-3").exists)
        XCTAssertTrue(element(app, "info.shared-links.offline").exists, "no cached links: offline, not empty")
        XCTAssertFalse(element(app, "info.shared-links.empty").exists)
        keepScreenshot("shared-offline", of: app)
    }
}
