import Foundation

/// The two catalog apps whose contained first-contact reader shipped before
/// the generic one (Plug-and-Play Wave A, A5 `I-a1`/`I-a3`/`I-a4`). This is
/// the one place that names them for onboarding: `AppOnboardingPolicy.supports`,
/// `AppOnboardingPolicy.acceptsIntake` and `AppOnboardingCopy`'s birth intake
/// copy all read it, and every other app takes the generic rule.
///
/// The table is frozen at exactly two entries; a unit test refuses a third.
/// A new app never joins it: it declares its own disclosure at the generic
/// version and an intake schema the provider sends, which `AppIntakeStatus`
/// has already validated field by field.
///
/// The decision is keyed by the slug in this table, never by the intake's
/// field names: the consent copy is built before any intake result exists.
public enum LegacyContainedOnboarding {
    /// What a legacy app's intake must look like for the phone to show it.
    public enum Intake: Equatable, Sendable {
        /// Exactly these typed fields; a `select` field named in
        /// `selectOptions` offers exactly those option values.
        case fields([String: AppIntakeStatus.FieldSpec.Kind], selectOptions: [String: Set<String>])
        /// Already complete: no fields and nothing missing.
        case completeWithNoFields
    }

    public struct Entry: Equatable, Sendable {
        public let slug: String
        public let disclosureVersion: Int64
        public let intake: Intake
        /// The export carries this app's intake labels (`appBot.onboarding.birth.*`).
        public let hasBirthIntakeCopy: Bool
    }

    /// Frozen: Moon and Andy only.
    public static let entries: [Entry] = [
        Entry(slug: "moon", disclosureVersion: 3,
              intake: .fields(["preferred_name": .text, "dob": .date, "birth_time": .time,
                               "birth_city": .text, "gender": .select],
                              selectOptions: ["gender": ["male", "female"]]),
              hasBirthIntakeCopy: true),
        Entry(slug: "andy", disclosureVersion: 2,
              intake: .completeWithNoFields,
              hasBirthIntakeCopy: false),
    ]

    public static func entry(for slug: String) -> Entry? {
        entries.first { $0.slug == slug }
    }

    /// Whether `intake` matches this entry's pinned shape exactly.
    public static func accepts(_ intake: AppIntakeStatus, for entry: Entry) -> Bool {
        switch entry.intake {
        case .completeWithNoFields:
            return intake.complete && intake.fields.isEmpty && intake.missing.isEmpty
        case let .fields(required, selectOptions):
            guard intake.fields.count == required.count,
                  Set(intake.fields.map(\.name)) == Set(required.keys),
                  intake.fields.allSatisfy({ required[$0.name] == $0.kind }) else { return false }
            for (name, options) in selectOptions {
                guard let field = intake.fields.first(where: { $0.name == name }),
                      Set(field.options?.map(\.value) ?? []) == options else { return false }
            }
            return true
        }
    }

    /// Only a legacy entry has intake labels in the export.
    public static func hasBirthIntakeCopy(_ slug: String) -> Bool {
        entry(for: slug)?.hasBirthIntakeCopy ?? false
    }
}
