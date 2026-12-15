@testable import AtumNativeAPI
import XCTest

/// Plug-and-Play A5 `I-a1`/`I-a3`/`I-a4`: the two legacy contained readers
/// live in one frozen table, and every other app takes the generic rule.
final class LegacyContainedOnboardingTests: XCTestCase {
    private func intake(_ object: [String: Any]) throws -> AppIntakeStatus {
        try NativeAPI.decode(AppIntakeStatus.self, from: JSONSerialization.data(withJSONObject: object))
    }

    private func moonIntake(genders: [String] = ["male", "female"],
                            dropping: String? = nil) throws -> AppIntakeStatus {
        var fields: [[String: Any]] = [
            ["name": "preferred_name", "type": "text"], ["name": "dob", "type": "date"],
            ["name": "birth_time", "type": "time"], ["name": "birth_city", "type": "text"],
            ["name": "gender", "type": "select",
             "options": genders.map { ["value": $0, "label": $0] }],
        ]
        fields.removeAll { ($0["name"] as? String) == dropping }
        return try intake(["complete": false, "missing": fields.map { $0["name"]! }, "fields": fields])
    }

    func testTableIsFrozenAtExactlyMoonAndAndy() {
        // A third entry is forbidden: a new app declares the generic version.
        XCTAssertEqual(LegacyContainedOnboarding.entries.count, 2)
        XCTAssertEqual(LegacyContainedOnboarding.entries.map(\.slug), ["moon", "andy"])
        let moon = LegacyContainedOnboarding.entry(for: "moon")
        XCTAssertEqual(moon?.disclosureVersion, 3)
        XCTAssertEqual(moon?.hasBirthIntakeCopy, true)
        XCTAssertEqual(moon?.intake, .fields(["preferred_name": .text, "dob": .date, "birth_time": .time,
                                              "birth_city": .text, "gender": .select],
                                             selectOptions: ["gender": ["male", "female"]]))
        let andy = LegacyContainedOnboarding.entry(for: "andy")
        XCTAssertEqual(andy?.disclosureVersion, 2)
        XCTAssertEqual(andy?.hasBirthIntakeCopy, false)
        XCTAssertEqual(andy?.intake, .completeWithNoFields)
        XCTAssertNil(LegacyContainedOnboarding.entry(for: "skinexa"))
        XCTAssertNil(LegacyContainedOnboarding.entry(for: "troly"))
    }

    func testSupportsReadsTheTableAndEveryOtherAppIsGeneric() {
        XCTAssertTrue(AppOnboardingPolicy.supports(disclosureVersion: 3, for: "moon"))
        XCTAssertFalse(AppOnboardingPolicy.supports(disclosureVersion: 1, for: "moon"))
        XCTAssertTrue(AppOnboardingPolicy.supports(disclosureVersion: 2, for: "andy"))
        XCTAssertFalse(AppOnboardingPolicy.supports(disclosureVersion: 3, for: "andy"))
        for slug in ["skinexa", "troly", "acme"] {
            XCTAssertTrue(AppOnboardingPolicy.supports(disclosureVersion: 1, for: slug))
            XCTAssertFalse(AppOnboardingPolicy.supports(disclosureVersion: 3, for: slug))
        }
    }

    func testAcceptsIntakeReadsTheTable() throws {
        XCTAssertTrue(AppOnboardingPolicy.acceptsIntake(try moonIntake(), for: "moon"))
        XCTAssertFalse(AppOnboardingPolicy.acceptsIntake(try moonIntake(genders: ["male", "female", "other"]),
                                                         for: "moon"))
        XCTAssertFalse(AppOnboardingPolicy.acceptsIntake(try moonIntake(dropping: "birth_city"), for: "moon"))
        let complete = try intake(["complete": true, "missing": [], "fields": []])
        XCTAssertTrue(AppOnboardingPolicy.acceptsIntake(complete, for: "andy"))
        XCTAssertFalse(AppOnboardingPolicy.acceptsIntake(try moonIntake(), for: "andy"))
        // A generic app with the very same field names is not Moon: the
        // decision is keyed by the table, never by the intake's field names.
        XCTAssertTrue(AppOnboardingPolicy.acceptsIntake(try moonIntake(genders: ["x"]), for: "acme"))
        XCTAssertFalse(LegacyContainedOnboarding.hasBirthIntakeCopy("acme"))
        XCTAssertTrue(LegacyContainedOnboarding.hasBirthIntakeCopy("moon"))
        XCTAssertFalse(LegacyContainedOnboarding.hasBirthIntakeCopy("andy"))
    }

    func testFirstPartyTermsSlugsAreKeptUntilTheReleaseMatrix() {
        // `I-a2`: kept until Moon and Andy declare `about.terms_url`.
        XCTAssertEqual(AppOnboardingPolicy.firstPartySlugs, ["moon", "andy"])
    }
}
