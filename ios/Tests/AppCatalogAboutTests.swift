import AtumChat
import Foundation
import XCTest
@testable import AtumNativeAPI

/// Account-settings plan slice 2, iOS: the catalog's additive About fields
/// (`atum.app-catalog/1` amendment v1.2) and the cross-language public URL
/// seam (plan §3 D2). Fixtures are the platform pack copied verbatim into
/// `Fixtures/app-catalog-v1.2` (see its `PROVENANCE.md`): the shared vector
/// file and the real catalog bytes captured from the Matrix handler.
final class AppCatalogAboutTests: XCTestCase {
    // MARK: Fixtures

    private func packFile(_ path: String) throws -> Data {
        let folder = try XCTUnwrap(Bundle.module.url(forResource: "app-catalog-v1.2", withExtension: nil))
        return try Data(contentsOf: folder.appendingPathComponent(path))
    }

    private func vectors() throws -> (accept: [String], reject: [String]) {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: packFile("fixtures/public-urls.json")) as? [String: Any])
        XCTAssertEqual(object["profile"] as? String, "atum.app-public-url-vectors/1")
        return (try XCTUnwrap(object["accept"] as? [String]), try XCTUnwrap(object["reject"] as? [String]))
    }

    /// A complete catalog entry (the signed fixtures are partial descriptors)
    /// with `about` merged in.
    private func entry(_ about: [String: Any] = [:], description: Any = NSNull()) -> [String: Any] {
        var entry: [String: Any] = [
            "app": "fixture-app", "app_id": "00000000-0000-4000-8000-00000000f001",
            "app_version_id": "00000000-0000-4000-8000-00000000f0a1",
            "name": ["en": "Fixture"], "subtitle": NSNull(), "description": description,
            "icon": NSNull(), "accent": NSNull(), "affiliation": "third_party", "verified": false,
            "availability": "available", "roster_default": false, "roster_order": 1,
            "supported_modes": ["direct"], "has_surface": true,
            "link": ["mode": "external_account", "state": "never_linked"],
            "bot": [
                "v": 1, "user_id": "@app-fixture:atumplatform.com", "handle": "fixture_bot",
                "display_name": "Fixture",
                "avatar": ["url": "https://cdn.atumplatform.com/apps/fixture-bot.png",
                           "sha256": String(repeating: "b", count: 64)],
                "device_generation": 1,
                "device": ["device_id": "FIXTURE.1", "ed25519": String(repeating: "A", count: 43),
                           "curve25519": String(repeating: "B", count: 43)],
                "state": "active", "groups": false, "consent": "required", "disclosure_version": 1,
                "open_route_id": "open", "open_shared_memory": false, "purchase_route_id": "purchase",
                "transport_mode": "legacy_turn",
            ] as [String: Any],
        ]
        entry.merge(about) { _, new in new }
        return entry
    }

    private func decode(_ entries: [[String: Any]]) throws -> [AppDescriptor] {
        let body = try JSONSerialization.data(withJSONObject: ["profile": AppCatalogResponse.profile, "apps": entries])
        return try NativeAPI.decode(AppCatalogResponse.self, from: body).apps
    }

    // MARK: Plan §3 D2: the public URL seam

    /// Every URL the platform's `AppPublicUrlSchema` accepts is accepted by
    /// iOS unchanged, so a declared legal URL never blocks onboarding here.
    func testIOSAcceptsEveryURLThePlatformAccepts() throws {
        let accept = try vectors().accept
        XCTAssertFalse(accept.isEmpty)
        for raw in accept {
            let url = AppOnboardingPolicy.validLegalURL(raw)
            XCTAssertNotNil(url, "iOS refuses a platform-accepted URL: \(raw.prefix(80))")
            XCTAssertEqual(url?.absoluteString, raw, "Foundation re-encoded \(raw.prefix(80))")
        }
    }

    /// The malformed classes iOS itself refuses, taken from the platform's
    /// `reject` list: no scheme other than lowercase `https`, no credentials,
    /// no fragment, no whitespace, control or non-ASCII character, no broken
    /// percent escape, nothing empty or over 2,048 characters. (The platform
    /// rule is the stricter intersection: the rest of its reject list, such as
    /// a query, an explicit port 443 or an IP literal, is refused where a
    /// registration is introduced and never reaches a catalog.)
    func testIOSRejectsTheKeyMalformedClassesCleanly() throws {
        let reject = try vectors().reject
        let malformed = reject.filter { raw in
            raw.isEmpty || raw.count > 2_048 || !raw.hasPrefix("https://")
                || raw.contains("#") || raw.hasPrefix("https://user")
                || raw.unicodeScalars.contains { !(0x21...0x7e).contains($0.value) }
                || raw.range(of: "%(?![0-9A-Fa-f]{2})", options: .regularExpression) != nil
                || raw.contains("\\") || raw.contains("<") || raw.contains("\"") || raw.contains("[b]")
        }
        XCTAssertGreaterThanOrEqual(malformed.count, 25, "the vector file lost its malformed cases")
        for raw in malformed {
            XCTAssertNil(AppOnboardingPolicy.validLegalURL(raw), "iOS accepts a malformed URL: \(raw.prefix(80).debugDescription)")
        }
        // The credential cases are in the shared file, not hand-written here.
        XCTAssertEqual(reject.filter { $0.hasPrefix("https://user") }.count, 2)
    }

    /// A malformed About link is dropped on its own: the catalog still
    /// decodes and onboarding is not blocked. A malformed Terms or Privacy URL
    /// keeps its existing fail-closed onboarding rule.
    func testAMalformedAboutLinkNeverBreaksTheCatalogOrOnboarding() throws {
        let reject = try vectors().reject
        let credentials = try XCTUnwrap(reject.first { $0.hasPrefix("https://user") })
        let apps = try decode([entry([
            "website_url": "http://fixture.example/",
            "support_url": credentials,
            "terms_url": "https://fixture.example/legal/terms",
            "developer_name": "   ",
        ])])
        let app = try XCTUnwrap(apps.first)
        XCTAssertNil(app.websiteURL)
        XCTAssertNil(app.supportURL)
        XCTAssertNil(app.developerName, "a blank developer name is no developer")
        XCTAssertFalse(app.hasMalformedLegalURL, "an About link never blocks onboarding")
        XCTAssertEqual(app.legalURL?.absoluteString, "https://fixture.example/legal/terms")
        XCTAssertTrue(AppOnboardingPolicy.hasRequiredLegalURL(for: app))
        XCTAssertTrue(AppManageReachability.onboardingReachable(app))

        // The platform's invalid-URL schema fixture: Terms over http.
        let invalid = try XCTUnwrap(JSONSerialization.jsonObject(
            with: packFile("fixtures/signed.invalid-about-url.response.json")) as? [String: Any])
        let invalidTerms = try XCTUnwrap(((invalid["apps"] as? [[String: Any]])?.first)?["terms_url"] as? String)
        let refused = try XCTUnwrap(try decode([entry(["terms_url": invalidTerms])]).first)
        XCTAssertNil(refused.termsURL)
        XCTAssertTrue(refused.hasMalformedLegalURL, "a malformed legal URL still fails closed")
        XCTAssertFalse(AppOnboardingPolicy.hasRequiredLegalURL(for: refused))
        XCTAssertFalse(AppManageReachability.onboardingReachable(refused))
    }

    // MARK: Real bytes (plan §8.5 slice 2)

    /// The iOS capture from the Matrix catalog handler decodes byte for byte;
    /// the declaring app carries all five About fields, the plain one none.
    /// The desktop capture decodes to the same About facts (both sets, both decoders).
    func testTheRealCatalogCapturesDecodeTheAboutFields() throws {
        for capture in ["fixtures/wire/ios-catalog-about.json", "fixtures/wire/desktop-catalog-about.json"] {
            let catalog = try NativeAPI.decode(AppCatalogResponse.self, from: packFile(capture))
            let declaring = try XCTUnwrap(catalog.apps.first { $0.developerName != nil }, capture)
            XCTAssertEqual(declaring.developerName, "Wire Fixture Studio")
            XCTAssertEqual(declaring.websiteURL?.absoluteString, "https://wire-managed.example/")
            XCTAssertEqual(declaring.privacyURL?.absoluteString, "https://wire-managed.example/legal/privacy")
            XCTAssertEqual(declaring.termsURL?.absoluteString, "https://wire-managed.example/legal/terms")
            XCTAssertEqual(declaring.supportURL?.absoluteString, "https://support.wire-managed.example/help")
            XCTAssertFalse(declaring.hasMalformedLegalURL)
            XCTAssertEqual(declaring.legalURL, declaring.termsURL, "Terms first, as onboarding reads it")

            let about = try XCTUnwrap(AppAboutPresentation(app: declaring))
            XCTAssertEqual(about.links.map(\.kind), [.website, .privacy, .terms, .support], "plan §6 order")
            XCTAssertEqual(about.links.map(\.host), ["wire-managed.example", "wire-managed.example",
                                                     "wire-managed.example", "support.wire-managed.example"])
            XCTAssertEqual(about.developerName, "Wire Fixture Studio")
            XCTAssertNotNil(about.description)

            for plain in catalog.apps where plain.appID != declaring.appID {
                XCTAssertNil(plain.developerName, plain.app)
                XCTAssertNil(plain.websiteURL, plain.app)
                XCTAssertNil(plain.supportURL, plain.app)
                XCTAssertNil(plain.termsURL, plain.app)
                XCTAssertNil(plain.privacyURL, plain.app)
                // A description alone still shows About, with that one row (plan D4).
                let plainAbout = AppAboutPresentation(app: plain)
                XCTAssertEqual(plainAbout?.links, plain.description == nil ? nil : [], plain.app)
                XCTAssertEqual(plainAbout == nil, plain.description == nil, plain.app)
            }
        }
    }

    /// The platform's schema fixtures: the declared values pass the iOS rule
    /// and land on the descriptor; an entry without `about` has none of the keys.
    func testTheSignedSchemaFixturesMapOntoTheDescriptor() throws {
        let with = try XCTUnwrap(JSONSerialization.jsonObject(
            with: packFile("fixtures/signed.with-about.response.json")) as? [String: Any])
        let declared = try XCTUnwrap((with["apps"] as? [[String: Any]])?.first)
        let keys = ["developer_name", "website_url", "privacy_url", "terms_url", "support_url"]
        let about = declared.filter { keys.contains($0.key) }
        XCTAssertEqual(Set(about.keys), Set(keys))
        let app = try XCTUnwrap(try decode([entry(about)]).first)
        XCTAssertEqual(app.developerName, declared["developer_name"] as? String)
        XCTAssertEqual(app.websiteURL?.absoluteString, declared["website_url"] as? String)
        XCTAssertEqual(app.privacyURL?.absoluteString, declared["privacy_url"] as? String)
        XCTAssertEqual(app.termsURL?.absoluteString, declared["terms_url"] as? String)
        XCTAssertEqual(app.supportURL?.absoluteString, declared["support_url"] as? String)

        let without = try XCTUnwrap(JSONSerialization.jsonObject(
            with: packFile("fixtures/signed.without-about.response.json")) as? [String: Any])
        let bare = try XCTUnwrap((without["apps"] as? [[String: Any]])?.first)
        XCTAssertTrue(Set(bare.keys).isDisjoint(with: keys))
    }

    // MARK: The About section (plan §5, §6)

    /// Absent fields decode exactly as before, and with no description either
    /// the section is hidden.
    func testNothingDeclaredHidesAbout() throws {
        let app = try XCTUnwrap(try decode([entry()]).first)
        XCTAssertNil(app.developerName)
        XCTAssertNil(app.websiteURL)
        XCTAssertNil(app.supportURL)
        XCTAssertNil(app.termsURL)
        XCTAssertNil(app.privacyURL)
        XCTAssertFalse(app.hasMalformedLegalURL)
        XCTAssertNil(AppAboutPresentation(app: app))
    }

    /// Only declared rows; a link the phone's link policy holds (a checkout
    /// page, a payment host) is not drawn, and a section with nothing left is hidden.
    func testOnlyDeclaredAllowedLinksAreDrawn() throws {
        XCTAssertEqual(LinkPolicy.appContentDecision(for: try XCTUnwrap(URL(string: "https://help.fixture.example/checkout"))),
                       .block)
        let partial = try XCTUnwrap(try decode([entry([
            "website_url": "https://fixture.example/",
            "support_url": "https://help.fixture.example/checkout",
        ])]).first)
        let about = try XCTUnwrap(AppAboutPresentation(app: partial))
        XCTAssertEqual(about.links.map(\.kind), [.website])
        XCTAssertEqual(about.links.first?.host, "fixture.example")
        XCTAssertNil(about.developerName)
        XCTAssertNil(about.description)

        let heldOnly = try XCTUnwrap(try decode([entry(["support_url": "https://help.fixture.example/checkout"])]).first)
        XCTAssertNil(AppAboutPresentation(app: heldOnly), "never an empty section")

        let developerOnly = try XCTUnwrap(try decode([entry(["developer_name": " Fixture Studio "])]).first)
        XCTAssertEqual(AppAboutPresentation(app: developerOnly)?.developerName, "Fixture Studio")
        XCTAssertEqual(AppAboutPresentation(app: developerOnly)?.links, [])
    }

    /// A developer name over 120 UTF-16 code units is not shown (the platform
    /// rule), and never fails the catalog.
    func testAnOverlongDeveloperNameIsDropped() throws {
        let app = try XCTUnwrap(try decode([entry(["developer_name": String(repeating: "a", count: 121)])]).first)
        XCTAssertNil(app.developerName)
        let fits = try XCTUnwrap(try decode([entry(["developer_name": String(repeating: "a", count: 120)])]).first)
        XCTAssertEqual(fits.developerName?.count, 120)
    }
}
