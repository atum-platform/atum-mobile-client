import Foundation
import os

/// The text of a day divider (B14): "Hôm nay", "Hôm qua", the weekday for
/// two to six days ago ("Thứ Hai"), otherwise the date.
///
/// - The day is judged in `calendar` (the app passes `Calendar.current`, the
///   device time zone).
/// - The words come from the app's language, not the device locale, so a
///   Vietnamese app on an English phone still says "Hôm nay". The caller
///   passes the locale the app's copy uses (`Locale(identifier:
///   LiveDesign.locale)`), the one source of the app language.
/// - Only today and yesterday use the system's relative formatting. On its
///   own it would say "Hôm kia" for two days ago in Vietnamese, which this
///   spec does not use; two to six days ago use an explicit weekday format.
/// - Words are Foundation's own date vocabulary, not app copy.
public enum DayLabel {
    public static func text(for day: Date, now: Date, calendar: Calendar = .current,
                            locale: Locale) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: day),
                                           to: calendar.startOfDay(for: now)).day ?? .max
        switch days {
        case 0, 1:
            // The relative formatter judges "today" against the real clock,
            // not `now`, so the day is decided here and only its word is
            // borrowed: the formatter is given the real today (or yesterday).
            let realToday = Date()
            let word = days == 0
                ? realToday
                : calendar.date(byAdding: .day, value: -1, to: realToday) ?? realToday
            return relativeFormatter(calendar: calendar, locale: locale).string(from: word)
        case 2...6:
            var style = Date.FormatStyle(locale: locale, calendar: calendar).weekday(.wide)
            style.capitalizationContext = .standalone
            style.timeZone = calendar.timeZone
            return day.formatted(style)
        default:
            var style = Date.FormatStyle(locale: locale, calendar: calendar).day().month(.wide)
            if !calendar.isDate(day, equalTo: now, toGranularity: .year) {
                style = style.year()
            }
            style.capitalizationContext = .standalone
            style.timeZone = calendar.timeZone
            return day.formatted(style)
        }
    }

    // MARK: Relative formatter cache

    private struct Key: Hashable {
        let locale: String
        let timeZone: String
        let calendar: Calendar.Identifier
    }

    private final class Cache: @unchecked Sendable {
        var formatters = [Key: DateFormatter]()
    }

    private static let cache = OSAllocatedUnfairLock(initialState: Cache())

    /// `Date.FormatStyle` has no `doesRelativeDateFormatting` equivalent for
    /// "Today"/"Yesterday", so only the relative formatter is cached.
    private static func relativeFormatter(calendar: Calendar, locale: Locale) -> DateFormatter {
        let key = Key(locale: locale.identifier, timeZone: calendar.timeZone.identifier,
                      calendar: calendar.identifier)
        return cache.withLock { box in
            if let formatter = box.formatters[key] { return formatter }
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.formattingContext = .standalone
            formatter.dateStyle = .medium
            formatter.timeStyle = .none
            formatter.doesRelativeDateFormatting = true
            box.formatters[key] = formatter
            return formatter
        }
    }
}
