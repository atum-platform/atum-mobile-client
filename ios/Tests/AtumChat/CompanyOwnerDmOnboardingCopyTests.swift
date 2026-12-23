import Foundation
import XCTest
@testable import AtumChat

final class CompanyOwnerDmOnboardingCopyTests: XCTestCase {
    func testAllFiveLocalesProvideCompleteNonEmptyCleanCopy() {
        let locales = ["en", "vi", "ja", "zh", "zh-Hant", "zh-hant"]
        let bannedSubstrings = [
            "stripe.com",
            "gift",
            "withdraw",
            "PENDING-COPY",
            "Private Chief of Staff",
        ]

        for locale in locales {
            for key in CompanyOwnerDmOnboardingCopy.Key.allCases {
                let value = CompanyOwnerDmOnboardingCopy.text(key, locale: locale, botName: "Evelyn")
                XCTAssertFalse(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                               "Empty copy for \(key.rawValue) in \(locale)")
                XCTAssertFalse(value.contains("{bot}"),
                               "Unsubstituted {bot} placeholder in \(key.rawValue) for \(locale)")
                for banned in bannedSubstrings {
                    XCTAssertFalse(
                        value.localizedCaseInsensitiveContains(banned),
                        "Banned text '\(banned)' found in \(key.rawValue) for \(locale): \(value)"
                    )
                }
            }
            // Verify {bot} name is actually interpolated into preparingTitle & retryTitle
            XCTAssertTrue(
                CompanyOwnerDmOnboardingCopy.text(.preparingTitle, locale: locale, botName: "Evelyn")
                    .contains("Evelyn"),
                "preparingTitle must include bot name in \(locale)"
            )
            XCTAssertTrue(
                CompanyOwnerDmOnboardingCopy.text(.retryTitle, locale: locale, botName: "Evelyn")
                    .contains("Evelyn"),
                "retryTitle must include bot name in \(locale)"
            )
        }

        // Verify lowercase zh-hant normalizes identically to zh-Hant
        for key in CompanyOwnerDmOnboardingCopy.Key.allCases {
            XCTAssertEqual(
                CompanyOwnerDmOnboardingCopy.text(key, locale: "zh-hant", botName: "Evelyn"),
                CompanyOwnerDmOnboardingCopy.text(key, locale: "zh-Hant", botName: "Evelyn")
            )
        }
    }
}
