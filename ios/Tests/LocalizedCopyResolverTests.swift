import Foundation
import XCTest
@testable import AtumNativeAPI

final class LocalizedCopyResolverTests: XCTestCase {
    private let version = "00000000-0000-4000-8000-088a99dcb870"

    // MARK: - LocalizedCopyResolver direct precedence

    func testDeterministicBCP47ResolutionOrder() {
        let multi: [String: String] = [
            "en": "Readings",
            "vi": "Luận Giải",
            "ja": "鑑定",
            "zh": "解读",
            "zh-Hant": "解讀",
        ]
        // 1. Exact & case-insensitive match (with `_` -> `-`)
        XCTAssertEqual(LocalizedCopyResolver.resolve(multi, locale: "en"), "Readings")
        XCTAssertEqual(LocalizedCopyResolver.resolve(multi, locale: "vi"), "Luận Giải")
        XCTAssertEqual(LocalizedCopyResolver.resolve(multi, locale: "ja"), "鑑定")
        XCTAssertEqual(LocalizedCopyResolver.resolve(multi, locale: "zh"), "解读")
        XCTAssertEqual(LocalizedCopyResolver.resolve(multi, locale: "zh-Hant"), "解讀")
        XCTAssertEqual(LocalizedCopyResolver.resolve(multi, locale: "zh-hant"), "解讀")
        XCTAssertEqual(LocalizedCopyResolver.resolve(multi, locale: "ZH_HANT"), "解讀")

        // 2. Language + Script prefix
        XCTAssertEqual(LocalizedCopyResolver.resolve(multi, locale: "zh-Hant-TW"), "解讀")
        XCTAssertEqual(LocalizedCopyResolver.resolve(multi, locale: "zh-Hant-HK"), "解讀")
        let withHans: [String: String] = [
            "en": "Readings",
            "zh": "简中默认",
            "zh-Hans": "简体中文",
            "zh-Hant": "繁體中文",
        ]
        XCTAssertEqual(LocalizedCopyResolver.resolve(withHans, locale: "zh-Hans-CN"), "简体中文")
        XCTAssertEqual(LocalizedCopyResolver.resolve(withHans, locale: "zh-Hant-TW"), "繁體中文")

        // 3. Base language subtag (including zh-Hans-CN -> zh when zh-Hans absent)
        XCTAssertEqual(LocalizedCopyResolver.resolve(multi, locale: "zh-Hans-CN"), "解读")
        XCTAssertEqual(LocalizedCopyResolver.resolve(multi, locale: "zh-CN"), "解读")
        XCTAssertEqual(LocalizedCopyResolver.resolve(multi, locale: "en-US"), "Readings")
        XCTAssertEqual(LocalizedCopyResolver.resolve(multi, locale: "ja-JP"), "鑑定")
        XCTAssertEqual(LocalizedCopyResolver.resolve(multi, locale: "vi-VN"), "Luận Giải")

        // 4. Fallback to "en"
        XCTAssertEqual(LocalizedCopyResolver.resolve(multi, locale: "fr-FR"), "Readings")
        XCTAssertEqual(LocalizedCopyResolver.resolve(multi, locale: "kok-Latn-IN"), "Readings")

        // 5. Fallback to "vi" when "en" is absent
        let viAndJa: [String: String] = ["vi": "Luận Giải", "ja": "鑑定"]
        XCTAssertEqual(LocalizedCopyResolver.resolve(viAndJa, locale: "de-DE"), "Luận Giải")

        // 6. Deterministic first non-empty value sorted by key when neither "en" nor "vi" exists
        let otherOnly: [String: String] = ["ko": "한국어", "de": "Deutsch", "ja": "日本語"]
        XCTAssertEqual(LocalizedCopyResolver.resolve(otherOnly, locale: "fr"), "Deutsch")

        // 7. Caller fallback when map is empty or whitespace-only
        XCTAssertEqual(LocalizedCopyResolver.resolve([:], locale: "en", fallback: "Fallback"), "Fallback")
        XCTAssertEqual(LocalizedCopyResolver.resolve(["en": "   ", "vi": "\n"], locale: "en", fallback: "Fallback"),
                       "Fallback")

        // Skips whitespace-only value for requested locale and falls through cleanly
        XCTAssertEqual(LocalizedCopyResolver.resolve(["ja": "   ", "en": "Readings"], locale: "ja"), "Readings")
    }

    // MARK: - AppWorkspaceSnapshot.RouteLabel

    func testRouteLabelAcceptsOpenBCP47AndPreservesBackwardsCompatibility() throws {
        // Legacy {vi, en} payload and init(vi:en:)
        let legacy = AppWorkspaceSnapshot.RouteLabel(vi: "Luận Giải", en: "Readings")
        XCTAssertEqual(legacy.vi, "Luận Giải")
        XCTAssertEqual(legacy.en, "Readings")
        XCTAssertEqual(legacy.localized(locale: "vi"), "Luận Giải")
        XCTAssertEqual(legacy.localized(locale: "en"), "Readings")
        XCTAssertEqual(legacy.localized(locale: "ja"), "Readings")

        // Open BCP-47 wire payload including future tags and script subtags
        let data = Data(#"""
        {
          "vi": "Luận Giải",
          "en": "Readings",
          "ja": "鑑定",
          "zh": "解读",
          "zh-Hant": "解讀",
          "kok-Latn-IN": "Future Label"
        }
        """#.utf8)
        let decoded = try NativeAPI.decode(AppWorkspaceSnapshot.RouteLabel.self, from: data)
        XCTAssertEqual(decoded.vi, "Luận Giải")
        XCTAssertEqual(decoded.en, "Readings")
        XCTAssertEqual(decoded.localized(locale: "ja"), "鑑定")
        XCTAssertEqual(decoded.localized(locale: "zh-Hans-CN"), "解读")
        XCTAssertEqual(decoded.localized(locale: "zh-Hant-TW"), "解讀")
        XCTAssertEqual(decoded.localized(locale: "zh-hant"), "解讀")
        XCTAssertEqual(decoded.localized(locale: "kok-Latn-IN"), "Future Label")
        XCTAssertEqual(decoded.localized(locale: "es-MX"), "Readings")

        // Single-locale non-vi/en payload is accepted
        let jaOnly = try NativeAPI.decode(AppWorkspaceSnapshot.RouteLabel.self, from: Data(#"{"ja":"占い"}"#.utf8))
        XCTAssertEqual(jaOnly.localized(locale: "ja-JP"), "占い")
        XCTAssertEqual(jaOnly.localized(locale: "en"), "占い")

        // Invalid payloads fail closed
        for bad in [
            #"{}"#,
            #"{"en":"   "}"#,
            #"{"en":"\#(String(repeating: "a", count: 121))"}"#,
            #"{"EN":"Upper"}"#,
            #"{"en_US":"Underscore"}"#,
            #"{"x":"TooShort"}"#,
        ] {
            XCTAssertThrowsError(try NativeAPI.decode(AppWorkspaceSnapshot.RouteLabel.self, from: Data(bad.utf8)), bad)
        }

        // > 16 keys rejected
        let tooMany = Dictionary(uniqueKeysWithValues: (0..<17).map { i in
            (String(format: "aa-%02d", i), "v\(i)")
        })
        let tooManyData = try JSONSerialization.data(withJSONObject: tooMany)
        XCTAssertThrowsError(try NativeAPI.decode(AppWorkspaceSnapshot.RouteLabel.self, from: tooManyData))
    }

    // MARK: - RawAppPanel.Tag

    func testRawAppPanelTagAcceptsOpenBCP47AndRejectsInvalidMaps() throws {
        func decodeWorkspace(tag: String) throws -> AppWorkspaceSnapshot {
            let body = Data("""
            {"profile":"atum.app-workspace/1","descriptor":{"app":"moon","app_version_id":"\(version)"},
             "manifest":{"profile":"atum.remote-app-manifest/1","app":{"slug":"moon","app_version_id":"\(version)"},
              "launch":{"profile":"atum.app-launch/1","path":"/atum/launch"},
              "routes":[{"id":"readings","label":{"vi":"Luận Giải","en":"Readings","ja":"鑑定","zh-Hant":"解讀"},
                         "icon":"book-2","path":"/readings","placements":["menu","composer"],"session":"required"}]},
             "web_origin":"https://moon.atumplatform.com","network_origins":[],
             "app_panel":{"profile":"atum.app-panel/1","pages":[{"route_id":"readings","glyph":"book-open-text","tag":\(tag)}]}}
            """.utf8)
            return try NativeAPI.decode(AppWorkspaceSnapshot.self, from: body)
        }

        // Multi-language BCP-47 tags including zh-Hant and future tags are accepted
        let multiTag = try decodeWorkspace(tag: #"{"vi":"Mới","en":"New","ja":"新着","zh":"新","zh-Hant":"最新","ko-KR":"신규"}"#)
        XCTAssertNotNil(multiTag.panel)
        XCTAssertEqual(multiTag.routes[0].label.localized(locale: "zh-Hant-TW"), "解讀")

        // Single-locale tag is accepted
        let singleTag = try decodeWorkspace(tag: #"{"ja":"新着"}"#)
        XCTAssertNotNil(singleTag.panel)

        // Invalid tags drop the panel without failing the manifest
        for badTag in [
            #"{}"#,
            #"{"en":"   "}"#,
            #"{"en":"12345678901"}"#,
            #"{"EN":"BadKey"}"#,
            #"{"en_US":"BadSep"}"#,
        ] {
            let ws = try decodeWorkspace(tag: badTag)
            XCTAssertNil(ws.panel, badTag)
            XCTAssertEqual(ws.routes.count, 1)
        }
    }

    // MARK: - StoreLocalizedCopy

    func testStoreLocalizedCopyAcceptsBCP47AndResolvesDeterministically() throws {
        let data = Data(#"""
        {
          "vi": "Nhật ký",
          "en": "Journal",
          "ja": "ジャーナル",
          "zh": "日志",
          "zh-Hant": "日誌",
          "zh-Hans-CN": "简体日志",
          "pt-BR": "Diário"
        }
        """#.utf8)
        let copy = try NativeAPI.decode(StoreLocalizedCopy.self, from: data)
        XCTAssertEqual(copy.localized(locale: "en"), "Journal")
        XCTAssertEqual(copy.localized(locale: "vi"), "Nhật ký")
        XCTAssertEqual(copy.localized(locale: "ja-JP"), "ジャーナル")
        XCTAssertEqual(copy.localized(locale: "zh-Hant"), "日誌")
        XCTAssertEqual(copy.localized(locale: "zh-hant"), "日誌")
        XCTAssertEqual(copy.localized(locale: "zh-Hant-TW"), "日誌")
        XCTAssertEqual(copy.localized(locale: "zh-Hans-CN"), "简体日志")
        XCTAssertEqual(copy.localized(locale: "zh-CN"), "日志")
        XCTAssertEqual(copy.localized(locale: "pt-BR"), "Diário")
        XCTAssertEqual(copy.localized(locale: "de-DE"), "Journal")

        // Missing Vietnamese still rejected per Store contract
        XCTAssertThrowsError(try NativeAPI.decode(StoreLocalizedCopy.self, from: Data(#"{"en":"Journal"}"#.utf8)))
        // > 16 locales rejected
        var tooMany: [String: String] = ["vi": "V"]
        for i in 0..<16 { tooMany[String(format: "aa-%02d", i)] = "v\(i)" }
        XCTAssertThrowsError(try NativeAPI.decode(StoreLocalizedCopy.self,
                                                  from: try JSONSerialization.data(withJSONObject: tooMany)))
    }

    // MARK: - AppLocalizedCopy

    func testAppLocalizedCopyResolvesAcrossBCP47Locales() throws {
        let data = Data(#"""
        {
          "vi": "Trợ lý",
          "en": "Assistant",
          "ja": "アシスタント",
          "zh": "助手",
          "zh-Hant": "助理"
        }
        """#.utf8)
        let copy = try NativeAPI.decode(AppLocalizedCopy.self, from: data)
        XCTAssertEqual(copy.localized(locale: "en-US"), "Assistant")
        XCTAssertEqual(copy.localized(locale: "vi-VN"), "Trợ lý")
        XCTAssertEqual(copy.localized(locale: "ja-JP"), "アシスタント")
        XCTAssertEqual(copy.localized(locale: "zh-Hans-CN"), "助手")
        XCTAssertEqual(copy.localized(locale: "zh-Hant-TW"), "助理")
        XCTAssertEqual(copy.localized(locale: "zh-hant"), "助理")
        XCTAssertEqual(copy.localized(locale: "es-ES"), "Assistant")

        // Fallback to vi when en is absent
        let viOnly = try NativeAPI.decode(AppLocalizedCopy.self, from: Data(#"{"vi":"Chỉ Việt"}"#.utf8))
        XCTAssertEqual(viOnly.localized(locale: "fr"), "Chỉ Việt")
    }

    // MARK: - LookPack & LookResolver

    func testLookPackAndResolvedLookUseLocalizedCopyResolver() throws {
        var raw = try LookFixtures.object()
        raw["pack_id"] = "00000000-0000-4000-8000-0000000000a2"
        raw["publisher"] = ["kind": "atum"]
        raw["name"] = [
            "en": "Dusk",
            "vi": "Hoàng hôn",
            "ja": "黄昏",
            "zh": "黄昏简",
            "zh-Hant": "黃昏繁",
            "fr-CA": "Crépuscule",
        ]
        raw["chat"] = ["background": LookFixtures.backgrounds(
            light: LookFixtures.ground(base: "#F4EFE6", tone: "light", layers: []))]
        let pack = try LookFixtures.decode(LookPack.self, raw)

        XCTAssertEqual(pack.localizedName(locale: "en-US"), "Dusk")
        XCTAssertEqual(pack.localizedName(locale: "vi"), "Hoàng hôn")
        XCTAssertEqual(pack.localizedName(locale: "ja-JP"), "黄昏")
        XCTAssertEqual(pack.localizedName(locale: "zh-Hans-CN"), "黄昏简")
        XCTAssertEqual(pack.localizedName(locale: "zh-Hant-TW"), "黃昏繁")
        XCTAssertEqual(pack.localizedName(locale: "zh-hant"), "黃昏繁")
        XCTAssertEqual(pack.localizedName(locale: "fr-CA"), "Crépuscule")
        XCTAssertEqual(pack.localizedName(locale: "es"), "Dusk")

        let choicesZhHant = LookResolver.pickerChoices(gallery: [pack], appPacks: [], locale: "zh-Hant-TW", atumTitle: "Atum")
        XCTAssertEqual(choicesZhHant.map(\.title), ["黃昏繁"])
        let choicesZhHans = LookResolver.pickerChoices(gallery: [pack], appPacks: [], locale: "zh-Hans-CN", atumTitle: "Atum")
        XCTAssertEqual(choicesZhHans.map(\.title), ["黄昏简"])
    }

    // MARK: - OpenAgentListing

    func testOpenAgentListingResolvesAcrossBCP47Locales() throws {
        let listing = try OpenAgentListing(
            listingID: "open/agents/researcher",
            displayName: "Researcher",
            title: [
                "en": "Researcher",
                "vi": "Nhà nghiên cứu",
                "ja": "リサーチャー",
                "zh": "研究员",
                "zh-Hant": "研究員",
            ],
            summary: [
                "vi": "Tóm tắt",
                "zh-Hant": "摘要",
            ],
            seatPriceProtons: 60_000,
            hireRequired: false
        )
        XCTAssertEqual(listing.title(locale: "en-US"), "Researcher")
        XCTAssertEqual(listing.title(locale: "vi-VN"), "Nhà nghiên cứu")
        XCTAssertEqual(listing.title(locale: "ja-JP"), "リサーチャー")
        XCTAssertEqual(listing.title(locale: "zh-Hans-CN"), "研究员")
        XCTAssertEqual(listing.title(locale: "zh-Hant-TW"), "研究員")
        XCTAssertEqual(listing.title(locale: "zh-hant"), "研究員")
        XCTAssertEqual(listing.title(locale: "pt-BR"), "Researcher")

        // When "en" is absent, falls back to "vi"
        XCTAssertEqual(listing.summary(locale: "zh-Hant-TW"), "摘要")
        XCTAssertEqual(listing.summary(locale: "de"), "Tóm tắt")
    }
}
