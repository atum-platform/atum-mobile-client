import Foundation
import XCTest
@testable import AtumExtensionCore

final class AtumISO8601Tests: XCTestCase {
    private func legacyParse(_ value: String) -> Date? {
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = precise.date(from: value) { return date }
        let whole = ISO8601DateFormatter()
        whole.formatOptions = [.withInternetDateTime]
        return whole.date(from: value)
    }

    func testParseMatchesISO8601DateFormatterAcrossFractionalWholeAndOffsets() throws {
        let valid = [
            "2026-12-25T10:30:45Z",
            "2026-12-25T10:30:45.1Z",
            "2026-12-25T10:30:45.12Z",
            "2026-12-25T10:30:45.123Z",
            "2026-12-25T10:30:45.123456Z",
            "2026-12-25T10:30:45+07:00",
            "2026-12-25T10:30:45-05:30",
            "2026-12-25T10:30:45.750+09:00",
            "2026-12-25T10:30:45+00:00",
            "2026-12-25T10:30:45+0700",
            "2026-12-25T10:30:45+07",
            "2024-02-29T23:59:59Z",
            "1970-01-01T00:00:00Z",
        ]
        for raw in valid {
            let expected = legacyParse(raw)
            let actual = AtumISO8601.parse(raw)
            XCTAssertNotNil(expected, raw)
            XCTAssertNotNil(actual, raw)
            if let expected, let actual {
                // ISO8601DateFormatter truncates sub-millisecond digits; AtumISO8601 preserves microsecond precision.
                XCTAssertEqual(actual.timeIntervalSince1970, expected.timeIntervalSince1970, accuracy: 0.001, raw)
            }
        }
        let micro = try XCTUnwrap(AtumISO8601.parse("2026-12-25T10:30:45.123456Z"))
        XCTAssertEqual(micro.timeIntervalSince1970, 1_798_194_645.123456, accuracy: 0.000_001)
    }

    func testParseHandlesNanosecondFractions() {
        let nano = AtumISO8601.parse("2026-12-25T10:30:45.123456789Z")
        let micro = AtumISO8601.parse("2026-12-25T10:30:45.123456Z")
        XCTAssertNotNil(nano)
        XCTAssertNotNil(micro)
        if let nano, let micro {
            XCTAssertEqual(nano.timeIntervalSince1970, micro.timeIntervalSince1970, accuracy: 0.000_001)
        }
    }

    func testParseRejectsInvalidInputs() {
        let invalid = [
            "",
            "not-a-date",
            "2026-12-25",
            "2026-12-25T10:30:45",
            "2026-13-01T10:30:45Z",
            "2026-02-29T10:30:45Z",
            "2026-02-30T10:30:45Z",
            "2026-12-25T25:00:00Z",
            "2026-12-25T10:30:45.Z",
            "2026-12-25T10:30:45Z extra",
            "2026-12-25 10:30:45Z",
        ]
        for raw in invalid {
            XCTAssertNil(AtumISO8601.parse(raw), "Expected nil for \(raw)")
        }
    }

    func testFormatMatchesISO8601DateFormatter() {
        let wholeDate = Date(timeIntervalSince1970: 1_798_194_645)
        let fracDate = Date(timeIntervalSince1970: 1_798_194_645.125)

        let legacyFrac = ISO8601DateFormatter()
        legacyFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        legacyFrac.timeZone = TimeZone(secondsFromGMT: 0)

        let legacyWhole = ISO8601DateFormatter()
        legacyWhole.formatOptions = [.withInternetDateTime]
        legacyWhole.timeZone = TimeZone(secondsFromGMT: 0)

        XCTAssertEqual(AtumISO8601.format(fracDate, fractionalSeconds: true), legacyFrac.string(from: fracDate))
        XCTAssertEqual(AtumISO8601.format(wholeDate, fractionalSeconds: true), legacyFrac.string(from: wholeDate))
        XCTAssertEqual(AtumISO8601.format(wholeDate, fractionalSeconds: false), legacyWhole.string(from: wholeDate))
        // Verify nearest-millisecond rounding avoids IEEE 754 float truncation.
        let oneMillis = Date(timeIntervalSince1970: 1_795_999_999.001)
        let oddMillis = Date(timeIntervalSince1970: 1_795_999_999.123)
        XCTAssertEqual(AtumISO8601.format(oneMillis, fractionalSeconds: true), legacyFrac.string(from: oneMillis))
        XCTAssertEqual(AtumISO8601.format(oddMillis, fractionalSeconds: true), legacyFrac.string(from: oddMillis))
    }

    func testFullDateParsingAndValidation() {
        XCTAssertNotNil(AtumISO8601.parseFullDate("2026-12-22"))
        XCTAssertNotNil(AtumISO8601.parseFullDate("2024-02-29"))
        XCTAssertEqual(AtumISO8601.formatFullDate(AtumISO8601.parseFullDate("2026-12-22")!), "2026-12-22")
        for bad in ["", "2026-2-2", "0000-01-01", "2026-02-29", "2026-02-30", "2026-13-01", "2026-12-22T00:00:00Z", "next tuesday"] {
            XCTAssertNil(AtumISO8601.parseFullDate(bad), "Expected nil for \(bad)")
        }
    }
}
