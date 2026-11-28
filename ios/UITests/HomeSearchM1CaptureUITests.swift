import AtumChat
import XCTest

/// ML3 S1/S2/S16 on the scripted Home (`-AtumScriptedMessageSearch`): the M1
/// results, the device-only scope and the list filters, light and dark, with
/// screenshots kept for comparison against the approved M1 frames.
final class HomeSearchM1CaptureUITests: TranscriptUITestCase {
    @MainActor
    func testResultsPrivateScopeAndFiltersLightAndDark() {
        addTeardownBlock { XCUIDevice.shared.appearance = .light }
        for appearance in [XCUIDevice.Appearance.light, .dark] {
            XCUIDevice.shared.appearance = appearance
            let suffix = appearance == .dark ? "dark" : "light"
            let app = XCUIApplication()
            app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
                + ["-AtumScriptedMessageSearch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                   "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
                + probeArguments
            app.launch()

            // S16: the filters under the field; Unread keeps only unread rows.
            let unread = element(app, "home.filter.unread")
            XCTAssertTrue(unread.waitForExistence(timeout: 15), boundedHierarchy(app))
            keepScreenshot("s16-filters-\(suffix)", of: app)
            unread.tap()
            XCTAssertTrue(waitFor(5) { unread.isSelected }, "Unread did not select")
            keepScreenshot("s16-unread-\(suffix)", of: app)
            element(app, "home.filter.all").tap()

            // S1: plain results grouped by chat, company-only label, coverage.
            let search = element(app, "home.search")
            var focused = false
            for _ in 0..<4 where !focused {
                search.tap()
                focused = waitFor(8) { (search.value(forKey: "hasKeyboardFocus") as? Bool) == true }
            }
            XCTAssertTrue(focused, "the Home search did not take focus")
            XCTAssertTrue(element(app, "home.search.scope.device").waitForExistence(timeout: 5), boundedHierarchy(app))
            keepScreenshot("m1-open-\(suffix)", of: app)
            search.typeText("launch\n")
            let list = element(app, "home.list")
            let personal = element(app, "home.messages.$luna-budget")
            XCTAssertTrue(personal.waitForExistence(timeout: 15), boundedHierarchy(app))
            let company = element(app, "home.messages.$launch-review")
            XCTAssertTrue(revealByScrolling(company, in: list), boundedHierarchy(app))
            let companyCard = element(app, "home.messages.room.!general:atum.test")
            XCTAssertTrue(companyCard.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Atum Studio"))
                .firstMatch.exists, "company label missing")
            XCTAssertFalse(element(app, "home.messages.$lan-photos").exists, "a private hit in plain results")
            keepScreenshot("m1-results-\(suffix)", of: app)

            // The settled coverage lives at the bottom of the lazy results list.
            let coverage = element(app, "home.search.coverage")
            XCTAssertTrue(revealByScrolling(coverage, in: list), boundedHierarchy(app))
            XCTAssertTrue(coverage.label.hasPrefix("Searched "), coverage.label)

            // S2: choosing the private scope clears the field; the private
            // term reaches only the device index, never a remote source.
            let remoteBefore = remoteSearches()
            let privateProbeStart = probeLines("home-actions.txt").count
            let deviceScope = element(app, "home.search.scope.device")
            deviceScope.tap()
            XCTAssertTrue(waitFor(5) { deviceScope.isSelected && (search.value as? String) != "launch" })
            search.tap()
            search.typeText("launch\n")
            let privateHit = element(app, "home.messages.$lan-photos")
            XCTAssertTrue(privateHit.waitForExistence(timeout: 15), boundedHierarchy(app))
            XCTAssertFalse(personal.exists, "a plain hit in private results")
            keepScreenshot("m1-private-\(suffix)", of: app)
            XCTAssertTrue(revealByScrolling(coverage, in: list), boundedHierarchy(app))
            XCTAssertTrue(coverage.label.contains("private chats on this device"), coverage.label)
            XCTAssertEqual(remoteSearches(), remoteBefore, "the private term reached a remote source")
            let privateProbes = probeLines("home-actions.txt").dropFirst(privateProbeStart)
            XCTAssertTrue(privateProbes.contains { $0.text == "deviceSearch launch" })
            XCTAssertTrue(privateProbes.contains { $0.text == "backfill start" })
            // Opening routes the exact event.
            XCTAssertTrue(revealByScrolling(privateHit, in: list, up: false), boundedHierarchy(app))
            privateHit.tap()
            XCTAssertTrue(waitFor(5) {
                self.probeLines("home-actions.txt").dropFirst(privateProbeStart)
                    .contains { $0.text == "openHit $lan-photos deviceOnly" }
            })
            app.terminate()
            XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
        }
    }

    @MainActor
    private func remoteSearches() -> Int {
        probeLines("home-actions.txt").map(\.text).filter {
            $0.hasPrefix("personalSearch ") || $0.hasPrefix("companySearch ") || $0.hasPrefix("peopleSearch ")
        }.count
    }
}
