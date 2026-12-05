import AtumDesign
import AtumNativeAPI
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
        XCTAssertEqual(
            AppOnboardingCopy.exportTermsState(catalog: shippedCatalog, slug: "acme", locale: "en"),
            .valid(shippedURL)
        )
        XCTAssertEqual(
            AppOnboardingCopy.exportTermsState(catalog: try AtumCopy(), slug: "acme", locale: "en"),
            .absent
        )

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

        // Build a valid catalog descriptor for `acme` to assert parity between AppStartPolicy and AppOnboardingCopy.
        let acmeCatalogData = try JSONSerialization.data(withJSONObject: [
            "profile": "atum.app-catalog/1",
            "apps": [[
                "app": "acme",
                "app_id": "00000000-0000-4000-8000-f6222a1106ee",
                "app_version_id": "00000000-0000-4000-8000-f1d11edf5c5c",
                "name": ["en": "Acme"], "subtitle": NSNull(), "description": NSNull(),
                "icon": NSNull(), "accent": NSNull(), "affiliation": NSNull(),
                "verified": false, "availability": "available", "roster_default": true,
                "roster_order": 5, "supported_modes": ["direct"], "has_surface": false,
                "terms_url": catalogFallbackURL.absoluteString,
                "link": ["mode": "external_account", "state": "never_linked"],
                "bot": [
                    "v": 1, "user_id": "@app-acme:atumplatform.com", "handle": "acme_bot",
                    "display_name": "Acme",
                    "avatar": ["url": "https://cdn.atumplatform.com/apps/acme/avatar.png",
                               "sha256": String(repeating: "a", count: 64)],
                    "device_generation": 1,
                    "device": ["device_id": "A.1", "ed25519": String(repeating: "A", count: 43),
                               "curve25519": String(repeating: "B", count: 43)],
                    "state": "active", "groups": false, "consent": "required",
                    "disclosure_version": 1, "open_route_id": "open",
                    "open_shared_memory": false, "purchase_route_id": "purchase",
                    "guest_enabled": true, "direct_profile": "atum.turn-memory/2",
                ] as [String: Any],
            ] as [String: Any]],
        ])
        let acmeWithValidCatalogTerms = try NativeAPI.decode(AppCatalogResponse.self, from: acmeCatalogData).apps[0]

        // Absent copy key cleanly uses the valid catalog terms_url across both AppStartPolicy and AppOnboardingCopy.
        let absentState = AppOnboardingCopy.exportTermsState(catalog: try AtumCopy(), slug: "acme", locale: "en")
        XCTAssertEqual(absentState, .absent)
        XCTAssertEqual(AppStartPolicy.action(for: acmeWithValidCatalogTerms, existingRoomID: nil,
                                             copyTerms: absentState), .startChat)
        XCTAssertTrue(AppStartPolicy.canStartChat(acmeWithValidCatalogTerms, copyTerms: absentState))
        XCTAssertEqual(
            AppOnboardingCopy(catalog: try AtumCopy(), locale: "en", slug: "acme", appName: "Acme",
                              catalogTermsURL: catalogFallbackURL)?.termsURL,
            catalogFallbackURL
        )

        // A terms page invalid in even one non-active locale reports `.invalid` and fails closed
        // consistently in BOTH AppStartPolicy and AppOnboardingCopy despite a valid catalog terms_url.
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
            let partialState = AppOnboardingCopy.exportTermsState(
                catalog: partialInvalid, slug: "acme", locale: "en"
            )
            XCTAssertEqual(partialState, .invalid)
            XCTAssertNil(AppOnboardingCopy.validatedExportTermsURL(
                catalog: partialInvalid, slug: "acme", locale: "en"
            ))
            XCTAssertEqual(AppStartPolicy.action(for: acmeWithValidCatalogTerms, existingRoomID: nil,
                                                 copyTerms: partialState), .none)
            XCTAssertFalse(AppStartPolicy.canStartChat(acmeWithValidCatalogTerms, copyTerms: partialState))
            XCTAssertNil(AppOnboardingCopy(
                catalog: partialInvalid, locale: "en", slug: "acme", appName: "Acme",
                catalogTermsURL: catalogFallbackURL
            ))
        }

        // A terms page that is not a plain https URL reports `.invalid` and fails closed across all gates.
        for bad in ["http://acme.atumplatform.com/terms", "https://u:p@acme.atumplatform.com/t",
                    "https://acme.atumplatform.com/t#x", "not a url"] {
            let badCatalog = try copy(url: bad)
            let badState = AppOnboardingCopy.exportTermsState(
                catalog: badCatalog, slug: "acme", locale: "en"
            )
            XCTAssertEqual(badState, .invalid, bad)
            XCTAssertNil(AppOnboardingCopy.validatedExportTermsURL(
                catalog: badCatalog, slug: "acme", locale: "en"
            ), bad)
            XCTAssertEqual(AppStartPolicy.action(for: acmeWithValidCatalogTerms, existingRoomID: nil,
                                                 copyTerms: badState), .none, bad)
            XCTAssertFalse(AppStartPolicy.canStartChat(acmeWithValidCatalogTerms, copyTerms: badState), bad)
            XCTAssertNil(AppOnboardingCopy(catalog: badCatalog, locale: "en",
                                           slug: "acme", appName: "Acme",
                                           catalogTermsURL: catalogFallbackURL), bad)
        }
    }

    func testAnIntakeFieldWithoutExportCopyIsNeverShownAsARawIdentifier() {
        XCTAssertEqual(AppOnboardingCopy.readableName("birth_city"), "Birth city")
        XCTAssertEqual(AppOnboardingCopy.readableName("company"), "Company")
        XCTAssertEqual(AppOnboardingCopy.readableName(""), "")
    }
}
