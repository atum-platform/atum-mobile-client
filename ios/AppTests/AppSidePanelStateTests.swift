import AtumChat
import AtumNativeAPI
import XCTest
@testable import AtumMobile

/// AS-11: the official app card (desktop `assistant-card/app-card.tsx`), the
/// app row's "Info" (`roster-context-menu.tsx` `RosterAppMenu`) and the panel
/// pages' glyphs and words (`app-bots/panel.tsx`).
@MainActor
final class AppSidePanelStateTests: XCTestCase {
    private func descriptor(description: [String: String]? = ["vi": "Mô tả Moon", "en": "About Moon"],
                            subtitle: [String: String]? = ["vi": "Lắng nghe", "en": "Listens"],
                            verified: Bool = true, availability: String = "available") throws -> AppDescriptor {
        let icon: [String: Any] = ["url": "https://cdn.atumplatform.com/apps/moon.png",
                                   "sha256": String(repeating: "a", count: 64)]
        let app: [String: Any] = [
            "app": "moon", "app_id": "00000000-0000-4000-8000-00000000a001",
            "app_version_id": "00000000-0000-4000-8000-f1d11edf5c5c",
            "name": ["vi": "Moon", "en": "Moon"],
            "subtitle": subtitle.map { $0 as Any } ?? NSNull(),
            "description": description.map { $0 as Any } ?? NSNull(),
            "icon": icon, "accent": NSNull(), "affiliation": "first_party",
            "verified": verified, "verification": "official", "availability": availability,
            "roster_default": true, "roster_order": 0, "supported_modes": ["direct"], "has_surface": true,
            "link": ["mode": "external_account", "state": "linked"],
        ]
        let body = try JSONSerialization.data(withJSONObject: ["profile": "atum.app-catalog/1", "apps": [app]])
        return try NativeAPI.decode(AppCatalogResponse.self, from: body).apps[0]
    }

    func testCardShowsDescriptionElseSubtitleAndOpensOnlyWhenAvailable() throws {
        let card = AppCardPresentation(app: try descriptor(), rowID: "!moon", locale: "vi")
        XCTAssertEqual(card.name, "Moon")
        XCTAssertEqual(card.about, "Mô tả Moon")
        XCTAssertTrue(card.isVerified)
        XCTAssertTrue(card.isAvailable)
        XCTAssertEqual(card.verification, .official)
        XCTAssertEqual(card.rowID, "!moon")

        XCTAssertEqual(AppCardPresentation(app: try descriptor(description: nil), rowID: "!moon",
                                           locale: "en").about, "Listens")
        // A blank phrase is not representable: `AppLocalizedCopy` (the desktop
        // catalog parser's rule) refuses it and the whole catalog with it.
        XCTAssertThrowsError(try descriptor(description: ["vi": " ", "en": " "]))
        XCTAssertNil(AppCardPresentation(app: try descriptor(description: nil, subtitle: nil),
                                         rowID: "!moon", locale: "en").about)
        let closed = AppCardPresentation(app: try descriptor(verified: false, availability: "unavailable"),
                                         rowID: "app:00000000-0000-4000-8000-00000000a001", locale: "en")
        XCTAssertFalse(closed.isAvailable)
        XCTAssertFalse(closed.isVerified)
    }

    func testInfoIsOfferedOnAppRowsButNotOnPlaceholders() {
        let chat = HomeRow(id: "!moon", kind: .app, name: "Moon")
        XCTAssertTrue(HomeRowActionPolicy.offersAppInfo(row: chat, hasAction: true))
        XCTAssertFalse(HomeRowActionPolicy.offersAppInfo(row: chat, hasAction: false))
        let notStarted = HomeRow(id: "app:00000000-0000-4000-8000-00000000a001", kind: .app, name: "Moon",
                                 awaitsStart: true)
        XCTAssertTrue(HomeRowActionPolicy.offersAppInfo(row: notStarted, hasAction: true))
        for kind in [HomeRow.Kind.person, .group, .assistant, .atum, .invitation] {
            XCTAssertFalse(HomeRowActionPolicy.offersAppInfo(row: HomeRow(id: "!x", kind: kind, name: "X"),
                                                             hasAction: true), "\(kind)")
        }
    }

    /// The app chat's `+` (desktop `useAppBotComposerActions`): every composer
    /// route but the chat itself and commerce, labelled in the app's language;
    /// a setup still pending keeps them (the tap leads into setup).
    func testComposerActionsComeFromTheManifestInTheAppsLanguage() throws {
        let version = "00000000-0000-4000-8000-f1d11edf5c5c"
        func route(_ id: String, _ en: String, _ vi: String, _ icon: String,
                   _ placements: String, session: String = "required") -> String {
            #"{"id":"\#(id)","label":{"vi":"\#(vi)","en":"\#(en)"},"icon":"\#(icon)","path":"/\#(id)","placements":\#(placements),"session":"\#(session)"}"#
        }
        let routes = [route("chat", "Chat", "Trò chuyện", "message", #"["menu","composer"]"#),
                      route("readings", "Readings", "Luận Giải", "book-2", #"["menu","composer"]"#),
                      route("library", "Library", "Thư viện", "books", #"["menu"]"#),
                      route("about", "About", "Giới thiệu", "info", #"["composer"]"#, session: "none"),
                      route("top-up", "Top up", "Nạp tin nhắn", "coin", #"["composer"]"#)]
        let workspace = try NativeAPI.decode(AppWorkspaceSnapshot.self, from: Data("""
        {"profile":"atum.app-workspace/1","descriptor":{"app":"moon","app_version_id":"\(version)"},
         "manifest":{"profile":"atum.remote-app-manifest/1","app":{"slug":"moon","app_version_id":"\(version)"},
          "launch":{"profile":"atum.app-launch/1","path":"/atum/launch"},"routes":[\(routes.joined(separator: ","))]},
         "web_origin":"https://moon.atumplatform.com","network_origins":[]}
        """.utf8))
        func moon(consent: String, direct: Bool = false, versionID: String? = nil) throws -> AppDescriptor {
            let device = #"{"device_id":"MOON.1","ed25519":"\#(String(repeating: "A", count: 43))","curve25519":"\#(String(repeating: "B", count: 43))"}"#
            return try NativeAPI.decode(AppCatalogResponse.self, from: Data("""
            {"profile":"\(AppCatalogResponse.profile)","apps":[{
             "app":"moon","app_id":"00000000-0000-4000-8000-00000000a001","app_version_id":"\(versionID ?? version)",
             "name":{"vi":"Moon","en":"Moon"},"subtitle":null,"description":null,"icon":null,"accent":null,
             \(direct ? #""intake_profile":"atum.app-intake-direct/1","# : "")
             "affiliation":"first_party","verified":true,"verification":"official","availability":"available",
             "roster_default":true,"roster_order":0,"supported_modes":["direct"],
             "matrix_room_context":"addressed_only","has_surface":true,
             "link":{"mode":"external_account","state":"linked"},
             "bot":{"v":1,"user_id":"@app-moon:atumplatform.com","handle":"moon_bot","display_name":"Moon",
              "avatar":{"url":"https://moon.atumplatform.com/a.png","sha256":"\(String(repeating: "a", count: 64))"},
              "device_generation":1,"device":\(device),"state":"active","groups":true,"consent":"\(consent)",
              "disclosure_version":3,"open_route_id":"chat","open_shared_memory":false,
              "purchase_route_id":"top-up"}}]}
            """.utf8)).apps[0]
        }

        let ready = try XCTUnwrap(AppBotPresentation(app: try moon(consent: "accepted"), locale: "vi",
                                                     workspace: workspace))
        XCTAssertTrue(ready.setupComplete)
        XCTAssertEqual(ready.composerActions.map(\.routeID), ["readings", "about"])
        XCTAssertEqual(ready.composerActions.map(\.label), ["Luận Giải", "Giới thiệu"])
        XCTAssertEqual(ready.composerActions.map(\.icon), ["book-2", "info"])
        // Bot API rich route buttons: the manifest's launchable session routes.
        XCTAssertEqual(ready.launchableRouteIDs, ["chat", "readings", "library", "top-up"])
        XCTAssertEqual(AppBotPresentation(app: try moon(consent: "accepted"), locale: "en",
                                          workspace: workspace)?.composerActions.map(\.label),
                       ["Readings", "About"])

        let pending = try XCTUnwrap(AppBotPresentation(app: try moon(consent: "required"), locale: "vi",
                                                       workspace: workspace))
        XCTAssertFalse(pending.setupComplete)
        XCTAssertEqual(pending.composerActions.map(\.routeID), ["readings", "about"])
        // Consent not accepted: the signed launch cannot start, so no route button is drawn.
        XCTAssertEqual(pending.launchableRouteIDs, [])
        // No manifest yet: no `+` until the read lands.
        XCTAssertEqual(AppBotPresentation(app: try moon(consent: "accepted"), locale: "vi")?.composerActions, [])
        XCTAssertEqual(AppBotPresentation(app: try moon(consent: "accepted"), locale: "vi")?.launchableRouteIDs, [])

        let registered = try moon(consent: "accepted", direct: true)
        XCTAssertTrue(try XCTUnwrap(AppBotPresentation(app: registered, locale: "vi")).hasProviderDirectIntake)
        let initiation = try NativeID("22222222-2222-4222-8222-222222222222")
        let relinked = try NativeID("22222222-2222-4222-8222-222222222223")
        let notice = AppBotSetupNotice(appID: registered.appID.rawValue, roomID: "!first:atumplatform.com", rowID: "notice")
        var history = ProviderIntakeNoticeHistory()
        let account = UUID()
        history.bind(account: account)
        history.fulfill([notice], app: registered, initiationID: initiation, account: account)
        history.reconcile(catalog: nil)
        history.reconcile(app: registered, setup: nil)
        history.reconcile(app: registered, setup: .ready(initiation))
        XCTAssertEqual(history.suppressed, [notice])
        history.reconcile(app: registered, setup: .ready(relinked))
        XCTAssertTrue(history.suppressed.isEmpty)
        history.fulfill([notice], app: registered, initiationID: relinked, account: account)
        let promoted = try moon(consent: "accepted", direct: true, versionID: "00000000-0000-4000-8000-f1d11edf5c5d")
        history.reconcile(app: promoted, setup: .ready(relinked))
        XCTAssertTrue(history.suppressed.isEmpty)
        history.fulfill([notice], app: registered, initiationID: relinked, account: account)
        history.bind(account: UUID())
        XCTAssertTrue(history.suppressed.isEmpty)
        history.fulfill([notice], app: registered, initiationID: relinked, account: account)
        XCTAssertTrue(history.suppressed.isEmpty)
    }

    /// The scripted Moon chat lists the fixture's composer routes only under
    /// `-AtumScriptedAppPanel`; Top up never shows.
    func testScriptedMoonComposerActions() {
        let flag = AtumLaunchArguments.scriptedAppPanelFlag
        XCTAssertEqual(ScriptedAppPanel.composerActions(locale: "vi", arguments: []), [])
        XCTAssertEqual(ScriptedAppPanel.composerActions(locale: "vi", arguments: [flag, "pages"]).map(\.label),
                       ["Luận Giải", "Nhân Duyên"])
        XCTAssertEqual(ScriptedAppPanel.composerActions(locale: "vi", arguments: [flag, "empty"]), [])
        XCTAssertEqual(ScriptedAppPanel.composerActions(locale: "vi", arguments: [flag, "failed"]), [])
        XCTAssertEqual(ScriptedAppPanel.composerActions(locale: "vi", arguments: [flag, "connect"]), [])
    }

    /// Desktop `appSurfaceGlyph`: the curated name itself first, then its legacy alias.
    func testPageGlyphTriesTheNameThenDesktopsAlias() {
        XCTAssertEqual(AppPanelGlyph.candidates("book-open-text"), ["book-open-text"])
        XCTAssertEqual(AppPanelGlyph.candidates("hearts"), ["hearts", "heart"])
        XCTAssertEqual(AppPanelGlyph.candidates("Message"), ["message", "chat-circle"])
        XCTAssertEqual(AppPanelGlyph.candidates("camera"), ["camera", "image"])
        XCTAssertEqual(AppPanelGlyph.aliases.count, 22)
    }

    /// Plug-and-play Phosphor collection: every curated icon resolves directly,
    /// every legacy alias target is in `PhosphorSymbols.curatedNames`, and unknown
    /// names fall back deterministically to `"app-window"`.
    func testAppPanelGlyphResolvesCuratedNamesAliasesAndFallback() {
        XCTAssertEqual(PhosphorSymbols.curatedNames.count, 287)
        for (alias, target) in AppPanelGlyph.aliases {
            XCTAssertTrue(
                PhosphorSymbols.curatedNames.contains(target),
                "Alias \(alias) -> \(target) is missing from PhosphorSymbols.curatedNames"
            )
        }
        XCTAssertEqual(AppPanelGlyph.resolvedName("books"), "books")
        XCTAssertEqual(AppPanelGlyph.resolvedName("book-2"), "book-open-text")
        XCTAssertEqual(AppPanelGlyph.resolvedName("hearts"), "heart")
        XCTAssertEqual(AppPanelGlyph.resolvedName("yin-yang"), "yin-yang")
        XCTAssertEqual(AppPanelGlyph.resolvedName("cards"), "cards")
        XCTAssertEqual(AppPanelGlyph.resolvedName("clock-search"), "clock")
        XCTAssertEqual(AppPanelGlyph.resolvedName("checklist"), "list-checks")
        XCTAssertEqual(AppPanelGlyph.resolvedName("  Hearts  "), "heart")
        XCTAssertEqual(AppPanelGlyph.resolvedName("  BOOK-2\n"), "book-open-text")
        XCTAssertEqual(AppPanelGlyph.resolvedName("unknown-future-icon"), "app-window")
        // REQ-ASC-2519: an icon the phone does not bundle falls back like any unknown name.
        XCTAssertFalse(PhosphorSymbols.curatedNames.contains("gift"))
        XCTAssertEqual(AppPanelGlyph.resolvedName("gift"), "app-window")
        XCTAssertEqual(AppPanelGlyph.resolvedName("   "), "app-window")
    }

    /// Composer actions stay locale-reactive via `localizedLabel(locale:)` and
    /// `LiveAppModel.init(appLanguage:)` avoids the startup `"vi"` race.
    func testComposerActionIsLocaleReactiveAndLiveAppModelHonorsInitialLanguage() throws {
        let routeLabel = try NativeAPI.decode(
            AppWorkspaceSnapshot.RouteLabel.self,
            from: Data(#"{"vi":"Luận Giải","en":"Readings","ja":"鑑定","zh-Hant":"解讀"}"#.utf8)
        )
        let action = AppBotComposerAction(routeID: "readings", routeLabel: routeLabel, locale: "vi", icon: "book-2")
        XCTAssertEqual(action.label, "Luận Giải")
        XCTAssertEqual(action.localizedLabel(locale: "en"), "Readings")
        XCTAssertEqual(action.localizedLabel(locale: "ja-JP"), "鑑定")
        XCTAssertEqual(action.localizedLabel(locale: "zh-Hant-TW"), "解讀")
        XCTAssertEqual(action.localizedLabel(locale: "zh-hant"), "解讀")

        let model = LiveAppModel(copyCatalog: nil, appLanguage: "en")
        XCTAssertEqual(model.appLanguage, "en")
    }

    func testCopyKeysAreInThePinnedExport() throws {
        let design = try LiveDesign()
        for key in [AppCardCopy.done, AppCardCopy.appCaption, AppCardCopy.openApp, AppCardCopy.verified,
                    AppCardCopy.menuInfo, AppPanelCopy.connect,
                    AppPanelCopy.unavailable, AppPanelCopy.retry, AppPanelCopy.loading,
                    AppPanelCopy.openIn, AppPanelCopy.noScreens, AppPanelCopy.failed] {
            XCTAssertTrue(design.copy.contains(key), key)
        }
        for locale in design.copy.locales {
            let label = try design.copy.text(AppPanelCopy.openIn, locale: locale, arguments: [.text("Moon")])
            XCTAssertTrue(label.contains("Moon"), locale)
        }
        XCTAssertEqual(try design.copy.text(AppPanelCopy.openIn, locale: "en", arguments: [.text("Moon")]),
                       "Open in Moon")
    }
    /// REQ-APP-PAGE-UNIFIED-LAUNCH-01: every chat entry point (`+`, chips,
    /// Bot API route buttons, notices) asks the presenter, which opens the
    /// model's page request in the chat's browser sheet at once, or reports
    /// false (the caller hands off) when the model's gate refuses.
    func testChatRoutesOpenTheModelsPageSheetOrFailClosed() throws {
        let app = AppBotPresentation(appID: "00000000-0000-4000-8000-00000000a001", slug: "moon",
                                     botUserID: "@app-moon:atumplatform.com", name: "Moon", subtitle: nil,
                                     avatarURL: try XCTUnwrap(URL(string: "https://moon.atumplatform.com/a.png")),
                                     avatarSHA256: String(repeating: "a", count: 64), accentHex: nil,
                                     verification: nil, purchaseRouteID: "top-up", setupComplete: true)
        let presenter = AppBotPresenter()
        XCTAssertFalse(presenter.openRoute(app, "readings"), "no model gate wired: fails closed")
        XCTAssertNil(presenter.pageRequest)
        XCTAssertFalse(presenter.covers)

        var asked = [(String, String, String?)]()
        presenter.routePage = { requested, routeID, startParam in
            asked.append((requested.slug, routeID, startParam))
            guard routeID == "readings" else { return nil }
            return AppBotPageRequest(routeID: routeID, startParam: startParam,
                                     actions: AppPanelActions(current: { _ in .loading }, refresh: { true },
                                                              launch: { _ in nil }),
                                     look: { _ in nil })
        }
        XCTAssertFalse(presenter.openRouteWithStartParam(app, "top-up", nil))
        XCTAssertNil(presenter.pageRequest)
        XCTAssertTrue(presenter.openRouteWithStartParam(app, "readings", "reading_42"))
        XCTAssertEqual(presenter.pageRequest?.routeID, "readings")
        XCTAssertEqual(presenter.pageRequest?.startParam, "reading_42")
        XCTAssertTrue(presenter.covers)
        XCTAssertTrue(presenter.openRoute(app, "readings"))
        XCTAssertNil(presenter.pageRequest?.startParam, "a plain route carries no start_param")
        XCTAssertEqual(asked.map { $0.1 }, ["top-up", "readings", "readings"])
        // Push-tap navigation and room change close it (`dismissPresentations`).
        presenter.dismissAll()
        XCTAssertNil(presenter.pageRequest)
        XCTAssertFalse(presenter.covers)
    }

    /// The live model's gate fails closed signed out, and a chat route never
    /// touches `appContentPage`, which stays the app terms page's.
    func testSignedOutModelRefusesRoutesAndTermsStayOnTheirOwnPage() throws {
        let model = LiveAppModel()
        let app = AppBotPresentation(appID: "00000000-0000-4000-8000-00000000a001", slug: "moon",
                                     botUserID: "@app-moon:atumplatform.com", name: "Moon", subtitle: nil,
                                     avatarURL: try XCTUnwrap(URL(string: "https://moon.atumplatform.com/a.png")),
                                     avatarSHA256: String(repeating: "a", count: 64), accentHex: nil,
                                     verification: nil, purchaseRouteID: "top-up", setupComplete: true)
        XCTAssertNil(model.appRoutePage(app, routeID: "readings", startParam: nil))
        XCTAssertNil(model.appRoutePage(app, routeID: "readings", startParam: "reading_42"))
        XCTAssertNil(model.appContentPage)
        let terms = try XCTUnwrap(URL(string: "https://moon.atumplatform.com/terms"))
        model.openAppTerms(terms)
        XCTAssertEqual(model.appContentPage?.url, terms)
        XCTAssertNil(model.appRoutePage(app, routeID: "readings", startParam: nil))
        XCTAssertEqual(model.appContentPage?.url, terms, "a refused route leaves the terms page alone")
        model.dismissAppContent()
        XCTAssertNil(model.appContentPage)
    }
}
