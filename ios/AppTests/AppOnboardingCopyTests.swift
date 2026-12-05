import AtumDesign
import XCTest
@testable import AtumMobile

/// The disclosure copy a catalog app's start flow shows. Moon and Andy keep
/// their pinned terms pages; a non-first-party app (`acme`) fails closed unless
/// it supplies a valid `https://` Terms/Privacy URL via `<slug>TermsURL` or the
/// authenticated catalog, and never receives Moon-shaped intake copy.
final class AppOnboardingCopyTests: XCTestCase {
    private let termsRoot = "src.matrix.mobile-copy.mobileChatCopy.appBot.onboarding."

    func testMoonAndAndyKeepTheirPinnedTermsAndIntakeCopy() throws {
        let catalog = try AtumCopy()
        let moon = try XCTUnwrap(AppOnboardingCopy(catalog: catalog, locale: "en", slug: "moon",
                                                   appName: "Moon"))
        XCTAssertEqual(moon.termsURL?.host, "moon.atumplatform.com")
        XCTAssertEqual(Set(moon.fieldLabels.keys),
                       ["preferred_name", "dob", "birth_time", "birth_city", "gender"])
        XCTAssertNotNil(moon.birthTimeHelper)

        let andy = try XCTUnwrap(AppOnboardingCopy(catalog: catalog, locale: "en", slug: "andy",
                                                   appName: "Andy"))
        XCTAssertEqual(andy.termsURL?.host, "andy.atumplatform.com")
        XCTAssertTrue(andy.fieldLabels.isEmpty)
    }

    func testANewAppFailsClosedWithoutAValidHTTPSLegalURLAndLoadsWhenCatalogSuppliesOne() throws {
        let catalog = try AtumCopy()
        let validCatalogURL = try XCTUnwrap(URL(string: "https://acme.example/terms"))
        for locale in catalog.locales {
            XCTAssertNil(AppOnboardingCopy(catalog: catalog, locale: locale,
                                           slug: "acme", appName: "Acme"),
                         "a non-first-party app without a Terms/Privacy URL must fail closed in \(locale)")
            let acme = try XCTUnwrap(AppOnboardingCopy(catalog: catalog, locale: locale,
                                                       slug: "acme", appName: "Acme",
                                                       catalogTermsURL: validCatalogURL),
                                     "acme has no disclosure copy in \(locale)")
            XCTAssertTrue(acme.consent.contains("Acme"), "\(locale): the consent names the app")
            XCTAssertTrue(acme.connecting.contains("Acme"), locale)
            XCTAssertFalse(acme.failure.isEmpty, locale)
            XCTAssertEqual(acme.termsURL, validCatalogURL, locale)
            XCTAssertTrue(acme.fieldLabels.isEmpty)
            XCTAssertNil(acme.birthTimeHelper)
        }

        for bad in ["http://acme.example/terms", "https://u:p@acme.example/terms",
                    "https://acme.example/terms#frag"] {
            let badURL = try XCTUnwrap(URL(string: bad))
            XCTAssertNil(AppOnboardingCopy(catalog: catalog, locale: "en",
                                           slug: "acme", appName: "Acme",
                                           catalogTermsURL: badURL), bad)
        }
    }

    /// Ships `acme`'s terms through the export alone: no Swift knows the app.
    func testANewAppsTermsPageComesFromTheExportWhenItShipsOne() throws {
        let catalogData = try AtumDesign.data(for: "Localizable.xcstrings")
        let contractData = try AtumDesign.data(for: "copy-contract.json")
        let locales = Set(try AtumDesign.manifest().locales)
        var catalog = try XCTUnwrap(JSONSerialization.jsonObject(with: catalogData) as? [String: Any])
        var strings = try XCTUnwrap(catalog["strings"] as? [String: Any])
        let key = termsRoot + "acmeTermsURL"

        func localizations(_ url: String) -> [String: Any] {
            ["localizations": Dictionary(uniqueKeysWithValues: locales.map {
                ($0, ["stringUnit": ["state": "translated", "value": url]])
            })]
        }
        var contract = try XCTUnwrap(JSONSerialization.jsonObject(with: contractData) as? [String: Any])
        var parameters = try XCTUnwrap(contract["parameters"] as? [String: Any])
        parameters[key] = []
        contract["parameters"] = parameters

        func copy(url: String) throws -> AtumCopy {
            strings[key] = localizations(url)
            catalog["strings"] = strings
            return try AtumCopy(
                catalogData: JSONSerialization.data(withJSONObject: catalog),
                contractData: JSONSerialization.data(withJSONObject: contract),
                locales: locales
            )
        }

        let shippedCatalog = try copy(url: "https://acme.atumplatform.com/terms")
        let shippedURL = try XCTUnwrap(AppOnboardingCopy.validatedExportTermsURL(
            catalog: shippedCatalog, slug: "acme", locale: "en"
        ))
        XCTAssertEqual(shippedURL.absoluteString, "https://acme.atumplatform.com/terms")

        let shipped = try XCTUnwrap(AppOnboardingCopy(
            catalog: shippedCatalog,
            locale: "en", slug: "acme", appName: "Acme"))
        XCTAssertEqual(shipped.termsURL, shippedURL)

        // Export copy takes precedence over catalogTermsURL (matching AppOnboardingPolicy.resolvedLegalURL).
        let catalogFallbackURL = try XCTUnwrap(URL(string: "https://acme.example/catalog-terms"))
        let both = try XCTUnwrap(AppOnboardingCopy(
            catalog: shippedCatalog, locale: "en", slug: "acme", appName: "Acme",
            catalogTermsURL: catalogFallbackURL
        ))
        XCTAssertEqual(both.termsURL, shippedURL)

        // Malformed catalog legal URL fails closed even when export copy or first-party copy is valid.
        XCTAssertNil(AppOnboardingCopy(
            catalog: shippedCatalog, locale: "en", slug: "acme", appName: "Acme",
            catalogTermsURL: nil, hasMalformedCatalogLegalURL: true
        ))
        XCTAssertNil(AppOnboardingCopy(
            catalog: try AtumCopy(), locale: "en", slug: "moon", appName: "Moon",
            hasMalformedCatalogLegalURL: true
        ))

        // A terms page invalid in even one non-active locale refuses validatedExportTermsURL and the bundle.
        var mixedLocales = Dictionary(uniqueKeysWithValues: locales.map {
            ($0, ["stringUnit": ["state": "translated", "value": "https://acme.atumplatform.com/terms"]])
        })
        if let otherLocale = locales.first(where: { $0 != "en" }) {
            mixedLocales[otherLocale] = ["stringUnit": ["state": "translated", "value": "http://acme.atumplatform.com/terms"]]
            strings[key] = ["localizations": mixedLocales]
            catalog["strings"] = strings
            let partialInvalid = try AtumCopy(
                catalogData: JSONSerialization.data(withJSONObject: catalog),
                contractData: JSONSerialization.data(withJSONObject: contract),
                locales: locales
            )
            XCTAssertNil(AppOnboardingCopy.validatedExportTermsURL(
                catalog: partialInvalid, slug: "acme", locale: "en"
            ))
            XCTAssertNil(AppOnboardingCopy(
                catalog: partialInvalid, locale: "en", slug: "acme", appName: "Acme",
                catalogTermsURL: catalogFallbackURL
            ))
        }

        // A terms page that is not a plain https URL refuses the whole bundle.
        for bad in ["http://acme.atumplatform.com/terms", "https://u:p@acme.atumplatform.com/t",
                    "https://acme.atumplatform.com/t#x", "not a url"] {
            let badCatalog = try copy(url: bad)
            XCTAssertNil(AppOnboardingCopy.validatedExportTermsURL(
                catalog: badCatalog, slug: "acme", locale: "en"
            ), bad)
            XCTAssertNil(AppOnboardingCopy(catalog: badCatalog, locale: "en",
                                           slug: "acme", appName: "Acme"), bad)
        }
    }

    func testAnIntakeFieldWithoutExportCopyIsNeverShownAsARawIdentifier() {
        XCTAssertEqual(AppOnboardingCopy.readableName("birth_city"), "Birth city")
        XCTAssertEqual(AppOnboardingCopy.readableName("company"), "Company")
        XCTAssertEqual(AppOnboardingCopy.readableName(""), "")
    }
}
