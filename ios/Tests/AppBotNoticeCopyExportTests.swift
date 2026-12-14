import AtumChat
import AtumDesign
import XCTest

/// Plug-and-Play A5 `I-c1`: the pinned export still carries the pre-lock
/// notice values (Moon/Andy named, birth wording), so the locked pending table
/// is what the phone shows; once the lock's re-export is pinned, the export
/// is read instead and must take the app name in every locale.
final class AppBotNoticeCopyExportTests: XCTestCase {
    func testPinnedExportFallsBackToTheLockOrResolvesWithTheAppName() throws {
        let copy = try AtumCopy()
        for key in AppBotNoticePendingCopy.Key.allCases {
            let current = AppBotNoticePendingCopy.exportIsCurrent(key, contains: copy.contains,
                                                                   parameterKinds: copy.parameterKinds)
            for locale in AppBotNoticePendingCopy.locales {
                let rendered = current
                    ? try copy.text(key.exportKey, locale: locale, arguments: [.text("Lan")])
                    : AppBotNoticePendingCopy.text(key, locale: locale, app: "Lan")
                XCTAssertTrue(rendered.contains("Lan"), "\(locale) \(key.rawValue)")
                XCTAssertFalse(rendered.contains("Moon") || rendered.contains("Andy"),
                               "\(locale) \(key.rawValue) names a first-party app")
            }
        }
        // Today's pin predates the lock.
        XCTAssertFalse(copy.contains(AppBotNoticePendingCopy.lockMarkerExportKey))
    }
}
