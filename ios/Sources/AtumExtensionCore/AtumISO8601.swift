import Foundation

/// Lock-free RFC 3339 / ISO 8601 date parsing and formatting backed by
/// Foundation's value-type `Date.ISO8601FormatStyle`, eliminating per-call
/// `ISO8601DateFormatter` / `DateFormatter` Obj-C allocations on hot paths.
public enum AtumISO8601 {
    private static let utc = TimeZone(secondsFromGMT: 0)!
    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: utc)
    private static let whole = Date.ISO8601FormatStyle(includingFractionalSeconds: false, timeZone: utc)
    private static let fullDate = Date.ISO8601FormatStyle(timeZone: utc).year().month().day()

    /// Parses a strict RFC 3339 / ISO 8601 internet date-time string with
    /// optional fractional seconds (including >6 sub-second digits) and
    /// explicit UTC or numeric timezone offset.
    public static func parse(_ value: String) -> Date? {
        guard let normalized = validatedRFC3339(value) else { return nil }
        if normalized.contains(".") {
            // Beyond nanoseconds the legacy formatter's result can differ
            // from simple truncation. Keep that rare wire format compatible.
            if value.utf8.count > 30 && value.utf8.dropFirst(20).prefix(10).allSatisfy(isASCIIDigit) {
                let legacy = ISO8601DateFormatter()
                legacy.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                return legacy.date(from: value)
            }
            guard let parsed = try? fractional.parse(normalized) else { return nil }
            // Match the formatter's Unix-millisecond conversion, including
            // Date's reference-epoch rounding at non-integral seconds.
            return Date(timeIntervalSince1970: (parsed.timeIntervalSince1970 * 1_000).rounded() / 1_000)
        }
        return try? whole.parse(normalized)
    }

    /// Formats `date` as UTC RFC 3339 (`YYYY-MM-DDTHH:mm:ss.SSSZ` when
    /// `fractionalSeconds` is true, otherwise `YYYY-MM-DDTHH:mm:ssZ`).
    /// Uses nearest-millisecond integer rounding to avoid IEEE 754 truncation
    /// and match `ISO8601DateFormatter` output identically.
    public static func format(_ date: Date, fractionalSeconds: Bool = true) -> String {
        let interval = date.timeIntervalSince1970
        guard let totalMillis = Int64(exactly: (interval * 1_000).rounded()),
              totalMillis >= Int64.min + 999 else {
            return (fractionalSeconds ? fractional : whole).format(date)
        }
        let wholeSeconds = totalMillis >= 0 ? totalMillis / 1_000 : (totalMillis - 999) / 1_000
        let millis = Int(totalMillis - wholeSeconds * 1_000)
        let base = whole.format(Date(timeIntervalSince1970: Double(wholeSeconds)))
        guard fractionalSeconds else { return base }
        guard base.hasSuffix("Z") else { return fractional.format(date) }
        return String(base.dropLast()) + String(format: ".%03dZ", millis)
    }

    /// Parses a strict `YYYY-MM-DD` Gregorian/ISO calendar date in UTC,
    /// rejecting impossible dates such as `2026-02-29` or `0000-01-01`.
    public static func parseFullDate(_ value: String) -> Date? {
        let bytes = Array(value.utf8)
        guard bytes.count == 10,
              bytes[4] == UInt8(ascii: "-"),
              bytes[7] == UInt8(ascii: "-"),
              let year = parseDigits(bytes, 0, 4), year > 0,
              let month = parseDigits(bytes, 5, 2), (1...12).contains(month),
              let day = parseDigits(bytes, 8, 2), (1...daysInMonth(year: year, month: month)).contains(day) else {
            return nil
        }
        guard let date = try? fullDate.parse(value),
              fullDate.format(date) == value else {
            return nil
        }
        return date
    }

    /// Formats `date` as a UTC `YYYY-MM-DD` calendar date.
    public static func formatFullDate(_ date: Date) -> String {
        fullDate.format(date)
    }

    /// Strict RFC 3339 grammar and calendar-bounds validation (rejects rolled
    /// calendar dates like `2026-02-29`, hours >= 24, and trailing garbage that
    /// `Date.ISO8601FormatStyle` otherwise accepts leniently). Truncates
    /// fractions to milliseconds and normalizes two-digit `+HH`/`-HH` offsets to
    /// `+HH:00`/`-HH:00`.
    private static func validatedRFC3339(_ value: String) -> String? {
        let b = Array(value.utf8)
        let n = b.count
        guard n >= 20, n <= 64 else { return nil }
        guard b[4] == UInt8(ascii: "-"),
              b[7] == UInt8(ascii: "-"),
              b[10] == UInt8(ascii: "T") || b[10] == UInt8(ascii: "t"),
              b[13] == UInt8(ascii: ":"),
              b[16] == UInt8(ascii: ":") else {
            return nil
        }
        guard let year = parseDigits(b, 0, 4),
              let month = parseDigits(b, 5, 2), (1...12).contains(month),
              let day = parseDigits(b, 8, 2), (1...daysInMonth(year: year, month: month)).contains(day),
              let hour = parseDigits(b, 11, 2), (0...23).contains(hour),
              let minute = parseDigits(b, 14, 2), (0...59).contains(minute),
              let second = parseDigits(b, 17, 2), (0...59).contains(second) else {
            return nil
        }

        var index = 19
        var fracStart: Int?
        var fracEnd = 19
        if index < n, b[index] == UInt8(ascii: ".") {
            index += 1
            let start = index
            while index < n, isASCIIDigit(b[index]) { index += 1 }
            guard index > start else { return nil }
            fracStart = start
            fracEnd = index
        }

        guard index < n else { return nil }
        let zoneStart = index
        let remaining = n - zoneStart
        var appendZeroMinutes = false
        if remaining == 1, b[zoneStart] == UInt8(ascii: "Z") || b[zoneStart] == UInt8(ascii: "z") {
            // Valid UTC suffix.
        } else if b[zoneStart] == UInt8(ascii: "+") || b[zoneStart] == UInt8(ascii: "-") {
            if remaining == 6, b[zoneStart + 3] == UInt8(ascii: ":") {
                guard let zh = parseDigits(b, zoneStart + 1, 2), (0...23).contains(zh),
                      let zm = parseDigits(b, zoneStart + 4, 2), (0...59).contains(zm) else { return nil }
            } else if remaining == 5 {
                guard let zh = parseDigits(b, zoneStart + 1, 2), (0...23).contains(zh),
                      let zm = parseDigits(b, zoneStart + 3, 2), (0...59).contains(zm) else { return nil }
            } else if remaining == 3 {
                guard let zh = parseDigits(b, zoneStart + 1, 2), (0...23).contains(zh) else { return nil }
                appendZeroMinutes = true
            } else {
                return nil
            }
        } else {
            return nil
        }

        let needsFractionTrim = fracStart.map { fracEnd - $0 > 3 } ?? false
        guard needsFractionTrim || appendZeroMinutes else { return value }
        var out = String(decoding: b[0..<(needsFractionTrim ? fracStart! + 3 : zoneStart)], as: UTF8.self)
        out += String(decoding: b[zoneStart..<n], as: UTF8.self)
        if appendZeroMinutes { out += ":00" }
        return out
    }

    private static func parseDigits(_ bytes: [UInt8], _ start: Int, _ count: Int) -> Int? {
        var result = 0
        for offset in 0..<count {
            let byte = bytes[start + offset]
            guard isASCIIDigit(byte) else { return nil }
            result = result * 10 + Int(byte - UInt8(ascii: "0"))
        }
        return result
    }

    private static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: 31
        case 4, 6, 9, 11: 30
        case 2: (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0) ? 29 : 28
        default: 0
        }
    }

    private static func isASCIIDigit(_ byte: UInt8) -> Bool {
        byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")
    }
}
