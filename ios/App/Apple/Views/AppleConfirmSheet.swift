import AtumChat
import Foundation
import SwiftUI

/// REQ-APPLE-INTEGRATIONS-01 Wave 3 (S4u, OD-2 / P0-3): the exact preview of
/// a create or complete the engine will save. It shows the operation, the
/// iOS default calendar or list it goes to, every value that will be saved
/// and the calm reason the sheet is asked for. Save answers `.confirmed`;
/// Cancel and a swipe down answer `.dismissed`, and nothing is saved. The
/// 90 s deadline, Stop and the background are the queue's: the sheet simply
/// leaves, and `ApplePromptPresenter` shows `confirm.timedOut` when it ran out.
struct AppleConfirmSheet: View {
    let design: LiveDesign
    let preview: AppleWritePreview
    let save: @MainActor () -> Void
    let cancel: @MainActor () -> Void

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: kit.space(.s4)) {
                Text(AppleSourcesText.text(design, AppleConfirmFields.titleKey(preview.operation)))
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("apple.confirm.title")
                if let reason = AppleSourcesPendingCopy.reason(preview.reason) {
                    Text(AppleSourcesText.text(design, reason))
                        .font(.footnote)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("apple.confirm.reason")
                }
                VStack(alignment: .leading, spacing: kit.space(.s3)) {
                    ForEach(AppleConfirmFields.rows(preview, locale: Locale(identifier: design.locale))) { row in
                        field(row)
                    }
                }
                .padding(kit.space(.s4))
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    RoundedRectangle(cornerRadius: kit.phoneRadius(.lg), style: .continuous)
                        .fill(atum.color(.cell, scheme: scheme))
                }
                VStack(spacing: kit.space(.s2)) {
                    Button(action: save) {
                        Text(AppleSourcesText.text(design, .confirmSave))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(AtumPrimaryButtonStyle(atum: atum, scheme: scheme))
                    .accessibilityIdentifier("apple.confirm.save")
                    Button(AppleSourcesText.text(design, .confirmCancel), action: cancel)
                        .buttonStyle(AtumQuietButtonStyle(atum: atum, scheme: scheme))
                        .accessibilityIdentifier("apple.confirm.cancel")
                }
            }
            .padding(kit.space(.s6))
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.medium, .large])
        .presentationBackground(atum.color(.ground, scheme: scheme))
        .accessibilityIdentifier("apple.confirm.sheet")
    }

    private func field(_ row: AppleConfirmFields.Row) -> some View {
        VStack(alignment: .leading, spacing: kit.space(.s1)) {
            Text(AppleSourcesText.text(design, row.label))
                .font(.footnote)
                .foregroundStyle(atum.color(.soft, scheme: scheme))
            ForEach(row.values(design), id: \.self) { value in
                Text(verbatim: value)
                    .font(.body)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("apple.confirm.field.\(row.label.rawValue)")
    }
}

/// The preview's rows: every value that will be saved, labelled with the
/// locked `field.*` words, never interpolated into a sentence.
enum AppleConfirmFields {
    struct Row: Identifiable, Equatable {
        enum Value: Equatable {
            /// The person's or the assistant's own text, shown as is.
            case verbatim(String)
            /// A locked word (`field.allDay`, `repeat.*`).
            case word(AppleSourcesPendingCopy.Key)
        }

        let label: AppleSourcesPendingCopy.Key
        let content: [Value]
        var id: String { label.rawValue }

        @MainActor
        func values(_ design: LiveDesign) -> [String] {
            content.map { value in
                switch value {
                case let .verbatim(text): text
                case let .word(key): AppleSourcesText.text(design, key)
                }
            }
        }
    }

    static func titleKey(_ operation: AppleWritePreview.Operation) -> AppleSourcesPendingCopy.Key {
        switch operation {
        case .createEvent: .confirmTitleCreateEvent
        case .createReminder: .confirmTitleCreateReminder
        case .completeReminder: .confirmTitleCompleteReminder
        }
    }

    static func rows(_ preview: AppleWritePreview, locale: Locale,
                     timeZone: TimeZone = .current) -> [Row] {
        var rows = [Row(label: .fieldTitle, content: [.verbatim(preview.title)])]
        if preview.operation == .createEvent, let start = preview.start {
            var when: [Row.Value] = [.verbatim(span(start: start, end: preview.end, allDay: preview.allDay,
                                                    locale: locale, timeZone: timeZone))]
            if preview.allDay { when.append(.word(.fieldAllDay)) }
            rows.append(Row(label: .fieldWhen, content: when))
        }
        if let due = preview.due {
            rows.append(Row(label: .fieldDue, content: [.verbatim(text(due, locale: locale, timeZone: timeZone))]))
        }
        if let rule = preview.repeatRule {
            rows.append(Row(label: .fieldRepeat, content: [.word(AppleSourcesPendingCopy.repeatRule(rule))]))
        }
        if let location = nonEmpty(preview.location) {
            rows.append(Row(label: .fieldLocation, content: [.verbatim(location)]))
        }
        if let notes = nonEmpty(preview.notes) {
            rows.append(Row(label: .fieldNotes, content: [.verbatim(notes)]))
        }
        rows.append(Row(label: .fieldDestination, content: [.verbatim(preview.destinationName)]))
        return rows
    }

    static func span(start: Date, end: Date?, allDay: Bool, locale: Locale, timeZone: TimeZone) -> String {
        let style = Date.FormatStyle(date: allDay ? .complete : .abbreviated, time: allDay ? .omitted : .shortened,
                                     locale: locale, timeZone: timeZone)
        guard let end, end > start else { return start.formatted(style) }
        if allDay {
            // EventKit's all-day end is the start of the next day.
            let last = end.addingTimeInterval(-1)
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            if calendar.isDate(last, inSameDayAs: start) { return start.formatted(style) }
            return (start..<last).formatted(Date.IntervalFormatStyle(date: .complete, time: .omitted,
                                                                     locale: locale, timeZone: timeZone))
        }
        return (start..<end).formatted(Date.IntervalFormatStyle(date: .abbreviated, time: .shortened,
                                                                locale: locale, timeZone: timeZone))
    }

    static func text(_ due: AppleReminderDue, locale: Locale, timeZone: TimeZone) -> String {
        switch due {
        case let .timed(date):
            return date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale,
                                                   timeZone: timeZone))
        case let .date(local):
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let date = calendar.date(from: DateComponents(year: local.year, month: local.month, day: local.day,
                                                          hour: 12)) ?? Date(timeIntervalSince1970: 0)
            return date.formatted(Date.FormatStyle(date: .complete, time: .omitted, locale: locale,
                                                   timeZone: timeZone))
        }
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
}
