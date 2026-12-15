import AtumChat
import AtumDesign
import AtumNativeAPI
import Foundation

struct AppOnboardingCopy: Equatable, Sendable {
    private static let root = "src.matrix.mobile-copy.mobileChatCopy.appBot.onboarding"
    private static let consentKey = root + ".consent"
    private static let connectingKey = root + ".connecting"
    private static let failureKey = root + ".failure"
    private static let preferredNameKey = root + ".birth.preferredName"
    private static let birthDateKey = root + ".birth.date"
    private static let birthTimeKey = root + ".birth.time"
    private static let birthTimeHelperKey = root + ".birth.timeHelper"
    private static let birthCityKey = root + ".birth.city"
    private static let genderKey = root + ".birth.gender"
    private static let genderMaleKey = root + ".birth.genderMale"
    private static let genderFemaleKey = root + ".birth.genderFemale"
    private static let readingsKey = root + ".readings"

    let consent: String
    let connecting: String
    let failure: String
    /// The app's validated `https://` Terms or Privacy page. First-party apps
    /// (Moon, Andy) use `<slug>TermsURL` from the copy export; non-first-party
    /// apps must ship a valid `https://` URL via `<slug>TermsURL` or the catalog.
    let termsURL: URL?
    let fieldLabels: [String: String]
    let genderLabels: [String: String]
    let birthTimeHelper: String?
    let readings: String?

    /// The terms page key the export uses for an app (`<slug>TermsURL`).
    private static func termsKey(_ slug: String) -> String { root + "." + slug + "TermsURL" }

    /// Classifies `<slug>TermsURL` across every locale in `catalog`:
    /// - `.absent` when neither strings nor contract declare `<slug>TermsURL`
    /// - `.valid(url)` when every shipped locale has a valid `https://` URL and
    ///   `locale` resolves to `url`
    /// - `.invalid` when `<slug>TermsURL` is present in any locale/contract but
    ///   incomplete across locales or fails `AppOnboardingPolicy.validLegalURL`.
    static func exportTermsState(catalog: AtumCopy, slug: String, locale: String) -> AppCopyTermsState {
        let key = termsKey(slug)
        guard catalog.contains(key) || catalog.parameterKinds(key) != nil else { return .absent }
        guard catalog.contains(key), !catalog.locales.isEmpty else { return .invalid }
        for exportLocale in catalog.locales {
            guard let raw = try? catalog.text(key, locale: exportLocale),
                  AppOnboardingPolicy.validLegalURL(raw) != nil else {
                return .invalid
            }
        }
        guard let raw = try? catalog.text(key, locale: locale),
              let url = AppOnboardingPolicy.validLegalURL(raw) else {
            return .invalid
        }
        return .valid(url)
    }

    /// Validates `<slug>TermsURL` across every locale in `catalog` and returns
    /// the validated `https://` URL for `locale`, or `nil` when absent or
    /// malformed in any locale.
    static func validatedExportTermsURL(catalog: AtumCopy, slug: String, locale: String) -> URL? {
        if case let .valid(url) = exportTermsState(catalog: catalog, slug: slug, locale: locale) {
            return url
        }
        return nil
    }

    /// Only a `LegacyContainedOnboarding` entry with birth intake copy (Moon)
    /// has intake labels in the export, keyed by that frozen table and never
    /// by the intake's field names (this copy is built before any intake
    /// result exists). Any other app's fields use the labels the provider
    /// declares at display time, or a readable form of the field name.
    private static func hasBirthIntakeCopy(_ slug: String) -> Bool {
        LegacyContainedOnboarding.hasBirthIntakeCopy(slug)
    }

    /// The phone accepts this bundle only when the producer supplied every
    /// required key in every shipped locale. No inline translation fallback is
    /// allowed in Swift. First-party apps (Moon, Andy) require `<slug>TermsURL`
    /// in the export; non-first-party apps fail closed unless a valid `https://`
    /// legal URL is supplied either in the export or by the catalog, and any
    /// malformed catalog legal URL always fails closed.
    init?(catalog: AtumCopy, locale: String, slug: String, appName: String,
          usesLegacyIntake: Bool = true, catalogTermsURL: URL? = nil,
          hasMalformedCatalogLegalURL: Bool = false) {
        guard !hasMalformedCatalogLegalURL else { return nil }
        let appName = AppBotNoticePendingCopy.displayName(appName, locale: locale)
        let includesBirthCopy = usesLegacyIntake && Self.hasBirthIntakeCopy(slug)
        guard Self.hasCompleteExport(catalog, slug: slug, appName: appName,
                                     includesBirthCopy: includesBirthCopy) else { return nil }
        let termsURL: URL
        switch Self.exportTermsState(catalog: catalog, slug: slug, locale: locale) {
        case .valid(let parsed):
            termsURL = parsed
        case .invalid:
            return nil
        case .absent:
            guard !AppOnboardingPolicy.isFirstParty(slug), let catalogTermsURL,
                  let parsed = AppOnboardingPolicy.validLegalURL(catalogTermsURL.absoluteString) else {
                return nil
            }
            termsURL = parsed
        }
        guard let consent = try? catalog.text(Self.consentKey, locale: locale,
                                              arguments: [.text(appName)]),
              let connecting = try? catalog.text(Self.connectingKey, locale: locale,
                                                  arguments: [.text(appName)]),
              let failure = try? catalog.text(Self.failureKey, locale: locale,
                                               arguments: [.text(appName)]) else { return nil }
        self.consent = consent
        self.connecting = connecting
        self.failure = failure
        self.termsURL = termsURL
        if includesBirthCopy {
            guard let preferredName = try? catalog.text(Self.preferredNameKey, locale: locale),
                  let birthDate = try? catalog.text(Self.birthDateKey, locale: locale),
                  let birthTime = try? catalog.text(Self.birthTimeKey, locale: locale),
                  let birthTimeHelper = try? catalog.text(Self.birthTimeHelperKey, locale: locale),
                  let birthCity = try? catalog.text(Self.birthCityKey, locale: locale),
                  let gender = try? catalog.text(Self.genderKey, locale: locale),
                  let genderMale = try? catalog.text(Self.genderMaleKey, locale: locale),
                  let genderFemale = try? catalog.text(Self.genderFemaleKey, locale: locale),
                  let readings = try? catalog.text(Self.readingsKey, locale: locale) else { return nil }
            fieldLabels = ["preferred_name": preferredName, "dob": birthDate,
                           "birth_time": birthTime, "birth_city": birthCity,
                           "gender": gender]
            genderLabels = ["male": genderMale, "female": genderFemale]
            self.birthTimeHelper = birthTimeHelper
            self.readings = readings
        } else {
            fieldLabels = [:]
            genderLabels = [:]
            birthTimeHelper = nil
            readings = nil
        }
    }

    /// `birth_city` as “Birth city”: the label for a field the export has no
    /// copy for, so a new app's intake is never shown as a raw identifier.
    static func readableName(_ name: String) -> String {
        let words = name.split(separator: "_").joined(separator: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    private static func hasCompleteExport(_ catalog: AtumCopy, slug: String,
                                          appName: String, includesBirthCopy: Bool) -> Bool {
        var keys = [consentKey, connectingKey, failureKey]
        let slugTermsKey = termsKey(slug)
        // First-party apps (Moon, Andy) require their copy-export terms page;
        // any other app shipping `<slug>TermsURL` must be complete and valid
        // `https://` in every locale (otherwise a catalog `https://` URL is required).
        let checksExportTerms = AppOnboardingPolicy.isFirstParty(slug) || catalog.contains(slugTermsKey)
        if checksExportTerms {
            keys.append(slugTermsKey)
        }
        if includesBirthCopy {
            keys += [preferredNameKey, birthDateKey, birthTimeKey, birthTimeHelperKey,
                     birthCityKey, genderKey, genderMaleKey, genderFemaleKey, readingsKey]
        }
        guard keys.allSatisfy(catalog.contains) else { return false }
        for locale in catalog.locales {
            guard (try? catalog.text(consentKey, locale: locale,
                                     arguments: [.text(appName)])) != nil,
                  (try? catalog.text(connectingKey, locale: locale,
                                     arguments: [.text(appName)])) != nil,
                  (try? catalog.text(failureKey, locale: locale,
                                     arguments: [.text(appName)])) != nil else { return false }
            for key in keys where ![consentKey, connectingKey, failureKey].contains(key) {
                guard let value = try? catalog.text(key, locale: locale) else { return false }
                if key == slugTermsKey, AppOnboardingPolicy.validLegalURL(value) == nil {
                    return false
                }
            }
        }
        return true
    }
}
