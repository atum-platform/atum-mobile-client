import AtumChat
import XCTest

/// Base for the revamp's XCUITests (plan §2.10). They run on the iOS
/// Simulator against scripted scenarios (S0 part B adds the data); there is no
/// device test runner profile (coordinator default C3). Agents never sign in
/// to a live account here.
///
/// Stability rules: animations off through `-AtumUITestNoAnimations`, frame
/// checks within 4 pt, waits of 2 s, the keyboard checked as
/// `app.keyboards.firstMatch.exists`, and focus by typing more text.
class AtumUITestCase: XCTestCase {
    /// §2.10: frame checks allow 4 pt.
    static let framePoints: CGFloat = 4
    /// §2.10: `waitForExistence(timeout: 2)`.
    class var waitSeconds: TimeInterval { 2 }

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    /// Launches the app with animations off and, when given, a scenario.
    @MainActor
    func launch(_ scenario: ScriptedScenario? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = AtumLaunchArguments.arguments(scenario: scenario)
        app.launch()
        return app
    }

    /// The assistant's synthetic footer, shared by typing-only and progress
    /// presentation. It is deliberately not `row.latest` or a notice event ID.
    @MainActor
    func workingRow(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: AccessibilityID.rowTyping).firstMatch
    }

    /// Check the footer itself, including its combined accessibility label;
    /// a matching static text elsewhere in the transcript is not sufficient.
    @MainActor @discardableResult
    func assertSingleWorkingRow(_ app: XCUIApplication, containing words: [String] = [],
                                file: StaticString = #filePath, line: UInt = #line) -> XCUIElementSnapshot? {
        // One snapshot keeps count, text and frame at the same instant. Some
        // scripted typing windows last only 1.5 seconds: repeated live queries
        // could accidentally compare the typing phase with the final answer.
        let root: XCUIElementSnapshot
        do { root = try app.snapshot() }
        catch { XCTFail("working-row snapshot failed: \(error)", file: file, line: line); return nil }
        var pending = [root]
        var rows: [XCUIElementSnapshot] = []
        while let node = pending.popLast() {
            if node.identifier == AccessibilityID.rowTyping { rows.append(node) }
            pending.append(contentsOf: node.children)
        }
        XCTAssertEqual(rows.count, 1, "exactly one working row", file: file, line: line)
        guard let row = rows.first else { return nil }
        for word in words {
            XCTAssertTrue(row.label.contains(word), "working row lacks \(word): \(row.label)", file: file, line: line)
        }
        return row
    }

    /// The element exists within the wait and its frame lies inside the
    /// container's, within the 4 pt tolerance (U1, U2).
    @MainActor
    func assertFullyInside(_ element: XCUIElement, _ container: XCUIElement,
                           file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: Self.waitSeconds), "missing \(element)", file: file, line: line)
        let inner = element.frame
        let outer = container.frame.insetBy(dx: -Self.framePoints, dy: -Self.framePoints)
        XCTAssertTrue(outer.contains(inner), "\(inner) is not inside \(container.frame)", file: file, line: line)
    }

    /// Keeps a screenshot in the result bundle for later extraction.
    @MainActor
    func keepScreenshot(_ name: String, of app: XCUIApplication) {
        keepScreenshot(name, screenshot: app.screenshot())
    }

    @MainActor
    func keepScreenshot(_ name: String, screenshot: XCUIScreenshot) {
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

// MARK: - The top scroll edge (HDR2)

extension AtumUITestCase {
    /// The launch arguments that turn on the app's scroll-edge probe
    /// (`ScrollEdgeProbe`, Debug): it writes `scroll-edges.txt` into `folder`.
    static func scrollEdgeProbeArguments(_ folder: URL) -> [String] {
        ["-AtumUITestProbeDir", folder.path, "-AtumUITestScrollEdgeProbe"]
    }

    /// One parsed entry from `ScrollEdgeProbe`'s `scroll-edges.txt`.
    struct ScrollEdgeEntry: Equatable {
        let raw: String
        let top: String
        let bottom: String?
        let isTranscript: Bool
        let y: Int?
        let height: Int?
        let safeTop: Int?
        let safeBottom: Int?

        init(_ raw: String) {
            self.raw = raw
            let tokens = raw.split(separator: " ").map(String.init)
            func field(_ prefix: String) -> String? {
                tokens.first(where: { $0.hasPrefix(prefix) }).map { String($0.dropFirst(prefix.count)) }
            }
            top = field("top=") ?? ""
            bottom = field("bottom=")
            isTranscript = field("transcript=") == "1"
            y = field("y=").flatMap(Int.init)
            height = field("h=").flatMap(Int.init)
            safeTop = (field("safeTop=") ?? field("safe=")).flatMap(Int.init)
            safeBottom = field("safeBottom=").flatMap(Int.init)
        }

        var hasTopLedge: Bool {
            let underTopBar = (safeTop ?? 1) > 0
            return underTopBar && !top.hasSuffix("/hidden") && (top == "hard" || top == "automatic")
        }
    }

    /// Reads the latest `ScrollEdgeProbe` snapshot and captures a screenshot
    /// for visual audit alongside the measured probe line.
    @MainActor
    func readScrollEdgeEntries(_ surface: String, in app: XCUIApplication, probe folder: URL,
                               file: StaticString = #filePath, line: UInt = #line) -> [ScrollEdgeEntry] {
        // The probe samples twice a second and writes only on a change.
        Thread.sleep(forTimeInterval: 1.5)
        keepScreenshot("hdr2-edge-\(surface)", of: app)
        let url = folder.appendingPathComponent("scroll-edges.txt")
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        guard let last = text.split(separator: "\n").last else {
            XCTFail("\(surface): the scroll-edge probe wrote nothing to \(url.path)", file: file, line: line)
            return []
        }
        // "<seconds> n=<count> | top=… | …"
        let fields = last.split(separator: " ", maxSplits: 1).last.map(String.init) ?? ""
        let entries = fields.components(separatedBy: " | ").dropFirst().map(ScrollEdgeEntry.init)
        print("MEASURE hdr2.edge \(surface) \(fields)")
        return entries
    }

    /// HDR2 (owner, 1 Dec 2026: "every page on mobile seems to have that
    /// weird ledge on the header"). The ledge is a scroll view under a bar
    /// left `automatic`, which iOS 26 resolves to the hard edge: a divider
    /// over a flat opaque band. The app's probe reports each vertical scroll
    /// view under a bar with the style UIKit holds; every one must be `soft`.
    /// A screenshot of the surface is kept beside the verdict.
    ///
    /// If a run reads `automatic` on every surface, the transcript included
    /// (LOOK-EDGE's verified soft edge), the probe cannot see SwiftUI's style
    /// on that OS; fix the probe, never the app's visuals.
    @MainActor
    func assertSoftTopEdges(_ surface: String, in app: XCUIApplication, probe folder: URL,
                            requiresScrollView: Bool = false,
                            file: StaticString = #filePath, line: UInt = #line) {
        let entries = readScrollEdgeEntries(surface, in: app, probe: folder, file: file, line: line)
        let underTopBar = entries.filter { ($0.safeTop ?? 1) > 0 }
        if requiresScrollView {
            XCTAssertFalse(underTopBar.isEmpty,
                           "\(surface): no scroll view under a top bar: \(entries.map(\.raw))",
                           file: file, line: line)
        }
        let ledges = underTopBar.filter(\.hasTopLedge).map(\.raw)
        XCTAssertTrue(ledges.isEmpty, "\(surface): a top scroll edge is not soft (the ledge): \(ledges)",
                      file: file, line: line)
    }
}
