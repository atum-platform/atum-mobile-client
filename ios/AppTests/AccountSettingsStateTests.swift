@testable import AtumMobile
import AtumChat
import AtumDesign
import AtumDrive
import AtumNativeAPI
import UIKit
import XCTest

final class AccountSettingsStateTests: XCTestCase {
    func testCachedDatesPreserveMediumStyleAndLocalOffset() {
        let date = Date(timeIntervalSince1970: 1_755_310_012.123)
        for id in ["en", "vi", "ja", "zh", "zh-Hant"] {
            let locale = Locale(identifier: id)
            let reference = DateFormatter()
            reference.locale = locale
            reference.dateStyle = .medium
            for zone in [TimeZone(secondsFromGMT: 0)!, TimeZone(secondsFromGMT: 25_200)!] {
                reference.timeZone = zone
                for timed in [false, true] {
                    reference.timeStyle = timed ? .short : .none
                    XCTAssertEqual(AtumCachedFormatters.mediumDate(date, locale: locale, includeTime: timed,
                                                                   timeZone: zone), reference.string(from: date), id)
                }
            }
        }
        let reference = ISO8601DateFormatter()
        reference.timeZone = .current
        reference.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        XCTAssertEqual(AtumCachedFormatters.localTimestamp(date, fractional: true), reference.string(from: date))
    }

    func testSectionIDsAndOrderStayStableAcrossCapabilityStates() {
        // Desktop #190's one index (`settings-index.ts` SETTINGS_APP_SECTIONS,
        // then SETTINGS_SCREEN_SECTIONS less Work; Store is named Discover).
        let expected = [
            "general", "account", "appearance", "notifications", "connections",
            "devices", "privacy", "billing", "help", "advanced",
            "chat", "teamSpace", "drive", "discover",
        ]
        let unknown = AccountSettingsCapabilities(
            memory: .unknown, pairedDevices: .unknown,
            google: .unknown, advanced: .unknown
        )
        let unavailable = AccountSettingsCapabilities.phone

        XCTAssertEqual(AccountSettingsState(accountID: "@an:atum.invalid",
                                            capabilities: unknown)
            .sections.map(\.rawValue), expected)
        XCTAssertEqual(AccountSettingsState(accountID: "@an:atum.invalid",
                                            capabilities: unavailable)
            .sections.map(\.rawValue), expected)
    }

    func testUnknownCapabilitiesRemainUnknownForTheSameAccount() {
        var state = AccountSettingsState(
            accountID: "@an:atum.invalid",
            capabilities: AccountSettingsCapabilities(memory: .unknown,
                                                       pairedDevices: .unknown,
                                                       google: .unknown,
                                                       advanced: .unknown)
        )
        state.select(.privacy)
        state.reconcile(
            accountID: "@an:atum.invalid",
            capabilities: AccountSettingsCapabilities(memory: .unknown,
                                                       pairedDevices: .unavailable,
                                                       google: .unknown,
                                                       advanced: .unavailable)
        )

        XCTAssertEqual(state.selectedSection, .privacy)
        XCTAssertEqual(state.capabilities.memory, .unknown)
        XCTAssertEqual(state.capabilities.google, .unknown)
    }

    func testAccountChangeDismissesOldDetailAndAdoptsNewCapabilities() {
        var state = AccountSettingsState(accountID: "@an:atum.invalid")
        state.open(AccountSettingsRoute(section: .privacy, row: .recoveryKey))
        let replacement = AccountSettingsCapabilities(
            memory: .unknown, pairedDevices: .available,
            google: .unavailable, advanced: .unavailable
        )

        state.reconcile(accountID: "@binh:atum.invalid", capabilities: replacement)

        XCTAssertEqual(state.accountID, "@binh:atum.invalid")
        XCTAssertNil(state.selectedSection)
        XCTAssertNil(state.pendingRow)
        XCTAssertEqual(state.capabilities, replacement)
        XCTAssertEqual(state.sections, AccountSettingsSectionID.allCases)
    }

    func testSoleRecoveryKeyStillRequiresSaveBeforeSignOut() {
        XCTAssertEqual(AccountSettingsState.signOutPrompt(
            holdsRecoveryKey: true,
            recoveryKeySavedOnThisPhone: false
        ), .saveRecoveryKey)
        XCTAssertEqual(AccountSettingsState.signOutPrompt(
            holdsRecoveryKey: true,
            recoveryKeySavedOnThisPhone: true
        ), .confirmation)
        XCTAssertEqual(AccountSettingsState.signOutPrompt(
            holdsRecoveryKey: false,
            recoveryKeySavedOnThisPhone: false
        ), .confirmation)
    }

    /// App, then Screens (desktop `SETTINGS_INDEX`): every section is drawn
    /// once, in exactly one group, and knows its group.
    func testGroupsDrawAppThenScreensInTheDesktopOrder() {
        let state = AccountSettingsState(accountID: "@an:atum.invalid")
        XCTAssertEqual(state.groups.map(\.rawValue), ["app", "screens"])
        XCTAssertEqual(AccountSettingsGroupID.app.sections.map(\.rawValue),
                       ["general", "account", "appearance", "notifications", "connections",
                        "devices", "privacy", "billing", "help", "advanced"])
        XCTAssertEqual(AccountSettingsGroupID.screens.sections.map(\.rawValue),
                       ["chat", "teamSpace", "drive", "discover"])
        let pages = state.groups.flatMap(\.sections)
        XCTAssertEqual(pages, state.sections, "every section is drawn once, in order")
        for group in AccountSettingsGroupID.allCases {
            for section in group.sections { XCTAssertEqual(section.group, group, section.rawValue) }
        }
    }

    /// The account face opens the index; each screen's entrance opens its own
    /// section (desktop `SETTINGS_ENTRANCES`).
    func testEntrancesOpenTheirSections() {
        XCTAssertEqual(AccountSettingsRoute.entrance(.accountFace), .index)
        XCTAssertNil(AccountSettingsRoute.entrance(.accountFace).section)
        XCTAssertEqual(AccountSettingsRoute.entrance(.chat), .section(.chat))
        XCTAssertEqual(AccountSettingsRoute.entrance(.teamSpace), .section(.teamSpace))
        XCTAssertEqual(AccountSettingsRoute.entrance(.drive), .section(.drive))
        XCTAssertEqual(AccountSettingsRoute.entrance(.discover), .section(.discover))
        for entrance in AccountSettingsRoute.Entrance.allCases where entrance != .accountFace {
            XCTAssertEqual(AccountSettingsRoute.entrance(entrance).section?.group, .screens, entrance.rawValue)
        }
    }

    /// Old ids keep working (desktop `SETTINGS_LEGACY_ROUTES`) and row routes
    /// land on their row (`SETTINGS_ROW_ROUTES`); an unknown id opens the index.
    func testOldDestinationsAndRowRoutesResolveToTheirNewHome() {
        let legacy: [String: AccountSettingsSectionID] = [
            "account": .account, "assistants": .chat, "protons": .billing, "general": .general,
            "connections": .connections, "devices": .devices, "privacy": .privacy, "help": .help,
            "advanced": .advanced, "apps": .connections, "assistant": .advanced, "cloud": .devices,
            "subscriptions": .connections, "store": .discover,
        ]
        for (id, section) in legacy {
            XCTAssertEqual(AccountSettingsRoute.legacy(id), .section(section), id)
        }
        for section in AccountSettingsSectionID.allCases {
            XCTAssertEqual(AccountSettingsRoute.legacy(section.rawValue), .section(section), section.rawValue)
        }
        XCTAssertEqual(AccountSettingsRoute.legacy("recovery"),
                       AccountSettingsRoute(section: .privacy, row: .recoveryKey))
        XCTAssertEqual(AccountSettingsRoute.legacy("signedInDevices"),
                       AccountSettingsRoute(section: .privacy, row: .signedInDevices))
        XCTAssertEqual(AccountSettingsRoute.legacy("reporting"),
                       AccountSettingsRoute(section: .privacy, row: .reporting))
        XCTAssertEqual(AccountSettingsRoute.legacy("versions"),
                       AccountSettingsRoute(section: .general, row: .update))
        XCTAssertEqual(AccountSettingsRoute.legacy("about"),
                       AccountSettingsRoute(section: .general, row: .update))
        XCTAssertEqual(AccountSettingsRoute.legacy("aiPlans"),
                       AccountSettingsRoute(section: .connections, row: .plans))
        XCTAssertEqual(AccountSettingsRoute.legacy("work"), .index, "the phone has no Work section")
        XCTAssertEqual(AccountSettingsRoute.legacy("nope"), .index)
    }

    /// A route opens its section and keeps its row until the page shows it;
    /// choosing another section drops the row; the index has none.
    func testRoutesOpenTheirSectionAndRowOnce() {
        var state = AccountSettingsState(accountID: "@an:atum.invalid")
        state.open(AccountSettingsRoute(section: .privacy, row: .reporting))
        XCTAssertEqual(state.selectedSection, .privacy)
        XCTAssertEqual(state.pendingRow, .reporting)
        state.rowShown()
        XCTAssertEqual(state.selectedSection, .privacy)
        XCTAssertNil(state.pendingRow)

        state.open(AccountSettingsRoute(section: .general, row: .update))
        state.select(.billing)
        XCTAssertEqual(state.selectedSection, .billing)
        XCTAssertNil(state.pendingRow, "a row never follows into another section")

        state.open(AccountSettingsRoute(section: nil, row: .update))
        XCTAssertNil(state.selectedSection)
        XCTAssertNil(state.pendingRow)
    }

    /// Desktop `PrivacyPane`: signed-in devices first, Reporting (moved from
    /// Help) after activity, and the recovery key last unless messages must
    /// be restored first. The wallet is no longer here (Billing & Protons).
    func testPrivacyPageFollowsTheDesktopSectionOrder() {
        XCTAssertEqual(PrivacyPageSection.order(restoresFirst: false),
                       [.devices, .chats, .memory, .activity, .reporting, .ignored, .recovery])
        XCTAssertEqual(PrivacyPageSection.order(restoresFirst: true),
                       [.recovery, .devices, .chats, .memory, .activity, .reporting, .ignored])
    }

    /// Settings › Chat lists Home's muted chats in Home's order, never an
    /// invitation or a row with no room to open (desktop filters invites).
    func testMutedChatsAreHomesEligibleMutedRows() {
        let rows = [
            HomeRow(id: "!a:atum.test", kind: .person, name: "An", isMuted: true),
            HomeRow(id: "!b:atum.test", kind: .group, name: "Family"),
            HomeRow(id: "!c:atum.test", kind: .invitation, name: "Invite", isMuted: true),
            HomeRow(id: "!d:atum.test", kind: .assistant, name: "Moon", isMuted: true),
            HomeRow(id: "!e:atum.test", kind: .app, name: "Andy", isMuted: true, canOpen: false),
            HomeRow(id: "app:soon", kind: .app, name: "Soon", isMuted: true, awaitsStart: true),
        ]
        XCTAssertEqual(AccountMutedChat.from(rows).map(\.id), ["!a:atum.test", "!d:atum.test"])
        XCTAssertEqual(AccountMutedChat.from([]), [])
    }

    /// Settings › Team Space: the open company with the tabs the phone's
    /// company sheet draws for this member; Workspace only with Company settings
    /// (an owner or admin once the theme answered), never Billing yet.
    func testTeamSpaceSummaryOffersOnlyTheTabsThePhoneDraws() {
        XCTAssertEqual(AccountTeamSpaceSummary.make(companyName: nil, menu: CompanyMenuAllowed()), .empty)
        XCTAssertEqual(AccountTeamSpaceSummary.make(companyName: "", menu: CompanyMenuAllowed(overview: true)),
                       .empty)
        XCTAssertEqual(AccountTeamSpaceSummary.make(companyName: "Anka",
                                                    menu: CompanyMenuAllowed(overview: true, members: true)),
                       AccountTeamSpaceSummary(companyName: "Anka", tabs: [.people, .ai]))
        XCTAssertEqual(AccountTeamSpaceSummary.make(companyName: "Anka", menu: CompanyMenuAllowed(settings: true)),
                       AccountTeamSpaceSummary(companyName: "Anka", tabs: [.workspace, .ai]))
        XCTAssertEqual(AccountTeamSpaceSummary.make(companyName: "Anka", menu: CompanyMenuAllowed(members: true)),
                       AccountTeamSpaceSummary(companyName: "Anka", tabs: []),
                       "no overview or settings: the company row and Open Team Space only")
    }

    /// Slice T `T-M2`: an owner or admin whose company theme answered gets the
    /// Workspace tab between People and AI; a member (or an unanswered theme)
    /// keeps exactly People and AI.
    func testTeamSpaceSummaryOffersWorkspaceOnlyWithCompanySettings() {
        XCTAssertEqual(AccountTeamSpaceSummary.make(companyName: "Anka",
                                                    menu: CompanyMenuAllowed(overview: true, settings: true,
                                                                             members: true)),
                       AccountTeamSpaceSummary(companyName: "Anka", tabs: [.people, .workspace, .ai]))
        XCTAssertEqual(AccountTeamSpaceSummary.make(companyName: "Anka",
                                                    menu: CompanyMenuAllowed(overview: true, members: true)),
                       AccountTeamSpaceSummary(companyName: "Anka", tabs: [.people, .ai]))
    }

    /// REL-B1: without beta features Settings lists no Team Space section and
    /// a route to it opens the index; with beta features both are unchanged.
    func testHiddenTeamSpaceIsNotListedAndItsRouteOpensTheIndex() {
        let hidden = AccountTeamSpaceSummary.make(companyName: "Anka", menu: CompanyMenuAllowed(overview: true))
            .gated(by: TeamSpaceBetaGate(betaFeatures: false))
        XCTAssertEqual(hidden, .hidden)
        XCTAssertEqual(AccountSettingsState.visibleSections(in: .screens, teamSpace: hidden), [.chat, .drive, .discover])
        XCTAssertEqual(AccountSettingsState.resolved(.entrance(.teamSpace), teamSpace: hidden), .index)
        XCTAssertEqual(AccountSettingsState.resolved(.legacy("recovery"), teamSpace: hidden),
                       AccountSettingsRoute(section: .privacy, row: .recoveryKey))

        let beta = AccountTeamSpaceSummary.make(companyName: "Anka", menu: CompanyMenuAllowed(overview: true))
            .gated(by: TeamSpaceBetaGate(betaFeatures: true))
        XCTAssertFalse(beta.hidden)
        XCTAssertEqual(AccountSettingsState.visibleSections(in: .screens, teamSpace: beta),
                       [.chat, .teamSpace, .drive, .discover])
        XCTAssertEqual(AccountSettingsState.resolved(.entrance(.teamSpace), teamSpace: beta), .section(.teamSpace))
        for summary in [hidden, beta] {
            XCTAssertFalse(AccountSettingsState.visibleSections(in: .app, teamSpace: summary).contains(.account),
                           "Account is the profile card")
        }
    }

    /// An available capability no longer reads "Not available" (audit D3).
    func testCapabilityStatusSaysNothingOnceLive() {
        XCTAssertEqual(AccountSettingsCapabilityStatus(.unknown), .loading)
        XCTAssertEqual(AccountSettingsCapabilityStatus(.unavailable), .notAvailableYet)
        XCTAssertEqual(AccountSettingsCapabilityStatus(.available), .live)
    }

    func testEmailSupportDraftsToTheSupportMailbox() throws {
        let url = try XCTUnwrap(AccountSupportMail.url(subject: "Atum support"))
        XCTAssertEqual(url.scheme, "mailto")
        XCTAssertEqual(url.absoluteString, "mailto:support@atumplatform.com?subject=Atum%20support")
    }

    /// Review r1: the balance line is desktop's `protons.balance` with the
    /// total only. It no longer names the Store beside the Discover row.
    @MainActor
    func testTheBalanceLineCarriesOnlyTheTotal() throws {
        let copy = try AtumCopy()
        XCTAssertEqual(AccountSettingsCopy.balanceKey, "desktop.atum.protons.balance")
        XCTAssertEqual(try copy.text(AccountSettingsCopy.balanceKey, locale: "en", arguments: [.text("1,240")]),
                       "1,240 Protons")
        XCTAssertEqual(try copy.text(AccountSettingsCopy.balanceKey, locale: "vi", arguments: [.text("1.240")]),
                       "1.240 Proton")
        for locale in Self.locales {
            let line = try copy.text(AccountSettingsCopy.balanceKey, locale: locale, arguments: [.text("1")])
            for store in ["Store", "Cửa hàng", "ストア", "商店"] {
                XCTAssertFalse(line.contains(store), "\(locale) names the Store: \(line)")
            }
        }
    }

    /// An export that said "What Atum knows" must not win over the desktop's
    /// "Connections" (`1043f1b48d7`).
    func testAStaleExportedTitleDoesNotWin() {
        XCTAssertEqual(AccountSettingsText.destinationConnections.resolved(locale: "en") { _ in
            "What Atum knows"
        }, "Connections")
        XCTAssertEqual(AccountSettingsText.destinationPrivacy.resolved(locale: "en") { _ in
            "exported"
        }, "exported")
    }

    func testApprovedVietnameseAndEnglishSectionFallbacks() {
        XCTAssertEqual(AccountSettingsText.destinationConnections.fallback(locale: "vi"), "Kết nối")
        XCTAssertEqual(AccountSettingsText.destinationConnections.fallback(locale: "en"), "Connections")
        XCTAssertEqual(AccountSettingsText.destinationPrivacy.fallback(locale: "vi"), "Riêng tư & bảo mật")
        XCTAssertEqual(AccountSettingsText.destinationPrivacy.fallback(locale: "en"), "Privacy & security")
        XCTAssertEqual(AccountSettingsText.destinationHelp.fallback(locale: "zh-Hant"), "說明")
        XCTAssertEqual(AccountSettingsText.thisIPhone.fallback(locale: "vi"), "iPhone này")
        XCTAssertEqual(AccountSettingsText.thisIPhone.fallback(locale: "ja"), "この iPhone")
        XCTAssertEqual(AccountSettingsText.shareActivityHelp.fallback(locale: "vi"),
                       "Cho người khác thấy bạn đã xem và đang soạn.")
        XCTAssertEqual(AccountSettingsText.shareActivityHelp.fallback(locale: "en"),
                       "Let others see your read receipts and typing.")
    }

    func testDesktopKeysUseTheDesktopNamespaceAndPhoneKeysTheirOwn() {
        XCTAssertEqual(AccountSettingsText.destinationPrivacy.exportKey,
                       "shared.matrix-settings-revamp-copy.copies.destinations.privacy")
        XCTAssertEqual(AccountSettingsText.thisIPhone.exportKey,
                       "shared.matrix-settings-revamp-copy.phoneSettingsCopy.thisIPhone")
        for key in AccountSettingsText.allCases {
            XCTAssertFalse(key.fallback(locale: "en").isEmpty, key.rawValue)
            XCTAssertFalse(key.fallback(locale: "vi").isEmpty, key.rawValue)
        }
    }

    // MARK: Five locales

    private static let locales = ["en", "vi", "ja", "zh", "zh-Hant"]

    /// The fourteen section titles in the five locales: desktop
    /// `settings-index-copy.ts` (wave 4n), with Discover for desktop's stale
    /// "Store".
    private static let destinationTitles: [String: [AccountSettingsSectionID: String]] = [
        "en": [.general: "General", .account: "Account", .appearance: "Appearance",
               .notifications: "Notifications", .connections: "Connections", .devices: "Devices & Macs",
               .privacy: "Privacy & security", .billing: "Billing & Protons", .help: "Help",
               .advanced: "Advanced", .chat: "Chat", .teamSpace: "Team Space", .drive: "Drive",
               .discover: "Discover"],
        "vi": [.general: "Chung", .account: "Tài khoản", .appearance: "Giao diện",
               .notifications: "Thông báo", .connections: "Kết nối", .devices: "Thiết bị & Mac",
               .privacy: "Riêng tư & bảo mật", .billing: "Thanh toán & Proton", .help: "Trợ giúp",
               .advanced: "Nâng cao", .chat: "Trò chuyện", .teamSpace: "Không gian nhóm", .drive: "Drive",
               .discover: "Khám phá"],
        "ja": [.general: "一般", .account: "アカウント", .appearance: "外観",
               .notifications: "通知", .connections: "接続", .devices: "デバイスと Mac",
               .privacy: "プライバシーと安全", .billing: "支払いと Proton", .help: "ヘルプ",
               .advanced: "詳細", .chat: "チャット", .teamSpace: "チームスペース", .drive: "Drive",
               .discover: "見つける"],
        "zh": [.general: "通用", .account: "账户", .appearance: "外观",
               .notifications: "通知", .connections: "连接", .devices: "设备与 Mac",
               .privacy: "隐私与安全", .billing: "账单与 Proton", .help: "帮助",
               .advanced: "高级", .chat: "聊天", .teamSpace: "团队空间", .drive: "Drive",
               .discover: "发现"],
        "zh-Hant": [.general: "一般", .account: "帳戶", .appearance: "外觀",
                    .notifications: "通知", .connections: "連接", .devices: "裝置與 Mac",
                    .privacy: "隱私與安全", .billing: "帳單與 Proton", .help: "說明",
                    .advanced: "進階", .chat: "聊天", .teamSpace: "團隊空間", .drive: "Drive",
                    .discover: "探索"],
    ]

    private static let groupTitles: [String: [AccountSettingsGroupID: String]] = [
        "en": [.app: "App", .screens: "Screens"],
        "vi": [.app: "Ứng dụng", .screens: "Màn hình"],
        "ja": [.app: "アプリ", .screens: "画面"],
        "zh": [.app: "应用", .screens: "页面"],
        "zh-Hant": [.app: "應用程式", .screens: "頁面"],
    ]

    /// What Settings shows for a destination in a locale: the export's text for
    /// the words it carries, the export's text or the phone's fallback for the
    /// words it owes. Exactly the path `AccountSettingsCopy.sectionTitle` takes.
    private func title(_ section: AccountSettingsSectionID, locale: String,
                       copy: AtumCopy, isPad: Bool = false) throws -> String {
        switch section.title(isPad: isPad) {
        case let .exported(key):
            return try copy.text(key, locale: locale)
        case let .owed(text):
            return text.resolved(locale: locale) { key in
                copy.contains(key) ? try? copy.text(key, locale: locale) : nil
            }
        }
    }

    func testSectionTitlesReadTheDesktopsWordsInAllFiveLocales() throws {
        let copy = try AtumCopy()
        XCTAssertEqual(Set(Self.locales), copy.locales, "the export gained or lost a locale")
        for locale in Self.locales {
            let expected = try XCTUnwrap(Self.destinationTitles[locale])
            XCTAssertEqual(Set(expected.keys), Set(AccountSettingsSectionID.allCases))
            for section in AccountSettingsSectionID.allCases {
                XCTAssertEqual(try title(section, locale: locale, copy: copy), expected[section],
                               "\(section.rawValue) in \(locale)")
            }
        }
    }

    func testGroupNamesReadTheDesktopsWordsInAllFiveLocales() throws {
        let copy = try AtumCopy()
        for locale in Self.locales {
            for group in AccountSettingsGroupID.allCases {
                XCTAssertEqual(try copy.text(group.titleKey, locale: locale), Self.groupTitles[locale]?[group],
                               "\(group.rawValue) in \(locale)")
            }
        }
    }

    /// Devices & Macs › This iPhone names the device the phone is.
    func testThisIPadReadsLikeThisIPhoneInEveryLocale() {
        let expected = ["en": "This iPad", "vi": "iPad này", "ja": "この iPad",
                        "zh": "这台 iPad", "zh-Hant": "這台 iPad"]
        for locale in Self.locales {
            XCTAssertEqual(AccountSettingsText.thisIPad.resolved(locale: locale) { _ in nil },
                           expected[locale], locale)
        }
    }

    func testSignOutDialogKeepsThePinnedDesktopWords() throws {
        let copy = try AtumCopy()
        XCTAssertEqual(try copy.text("src.matrix.mobile-copy.mobilePhoneCopy.signOutTitle", locale: "vi"),
                       "Đăng xuất khỏi iPhone này?")
        XCTAssertEqual(try copy.text("src.matrix.mobile-copy.mobilePhoneCopy.signOutBody", locale: "vi"),
                       "Các cuộc trò chuyện vẫn nằm trong tài khoản của bạn.")
    }

    func testAKeyTheExportCarriesWinsOverThePhonesFallback() {
        let text = AccountSettingsText.thisIPhone
        XCTAssertEqual(text.resolved(locale: "ja") { key in
            key == "shared.matrix-settings-revamp-copy.phoneSettingsCopy.thisIPhone" ? "exported" : nil
        }, "exported")
        XCTAssertEqual(text.resolved(locale: "ja") { _ in nil }, "この iPhone")
    }

    func testEveryFallbackReadsInAllFiveLocales() {
        // Seventeen of these used to read English in ja, zh and zh-Hant (audit D8).
        let brands: Set<AccountSettingsText> = [.google]
        for key in AccountSettingsText.allCases {
            let english = key.fallback(locale: "en")
            for locale in Self.locales {
                XCTAssertFalse(key.fallback(locale: locale).isEmpty, "\(key.rawValue) \(locale)")
            }
            for locale in ["ja", "zh", "zh-Hant"] where !brands.contains(key) {
                XCTAssertNotEqual(key.fallback(locale: locale), english,
                                  "\(key.rawValue) still reads English in \(locale)")
            }
        }
        XCTAssertEqual(AccountSettingsText.nameRequired.fallback(locale: "zh-Hant"), "請輸入名字。")
        XCTAssertEqual(AccountSettingsText.assistantPrepared.fallback(locale: "ja"), "アシスタントを準備しています")
    }

    func testReportingSwitchesReadInAllFiveLocales() {
        let keys: [AccountSettingsText] = [
            .shareCrashReports, .shareCrashReportsHelp,
            .shareUsageData, .shareUsageDataHelp, .reportingFooter,
        ]
        for key in keys {
            let values = Self.locales.map { key.fallback(locale: $0) }
            XCTAssertEqual(Set(values).count, Self.locales.count, key.rawValue)
            XCTAssertFalse(values.contains(where: \.isEmpty), key.rawValue)
        }
        XCTAssertEqual(AccountSettingsText.shareCrashReports.fallback(locale: "vi"),
                       "Chia sẻ báo cáo sự cố")
        XCTAssertEqual(AccountSettingsText.shareCrashReports.fallback(locale: "en"),
                       "Share crash reports")
        XCTAssertEqual(AccountSettingsText.shareUsageData.fallback(locale: "vi"),
                       "Chia sẻ dữ liệu sử dụng")
        XCTAssertEqual(AccountSettingsText.shareUsageData.fallback(locale: "en"),
                       "Share usage data")
    }

    func testLocaleSpellingsFindTheirTable() {
        XCTAssertEqual(AccountSettingsText.destinationHelp.fallback(locale: "zh_Hant_TW"), "說明")
        XCTAssertEqual(AccountSettingsText.destinationHelp.fallback(locale: "zh-Hans"), "帮助")
        XCTAssertEqual(AccountSettingsText.destinationHelp.fallback(locale: "ja_JP"), "ヘルプ")
        XCTAssertEqual(AccountSettingsText.destinationHelp.fallback(locale: "fr"), "Help")
    }


    @MainActor
    func testEveryExportKeyThePagesReadExistsInAllFiveLocales() throws {
        // `LiveDesign.text` stops the app on a missing key, so a key the new
        // code reads must be in the export in every locale.
        let copy = try AtumCopy()
        let keys = [
            "desktop.atum.settings.title",
            "src.matrix.copy.copies.ready", "src.matrix.copy.copies.connecting",
            "src.matrix.copy.copies.offline",
            "src.matrix.copy.copies.enrollmentAbsent",
            "src.matrix.profile-copy.copies.displayName",
            "src.matrix.profile-copy.copies.displayNameHint",
            "src.matrix.profile-copy.copies.nameFailed",
            "desktop.atum.account.changePhoto", "desktop.atum.account.removePhoto",
            "desktop.atum.account.photoUploading", "desktop.atum.account.photoTooLarge",
            "desktop.atum.account.photoFailed",
            "src.matrix.assistant-card.copy.assistantCardCopies.photoError",
            // AC-3 pages.
            "desktop.atum.protons.title", "desktop.common.loading",
            // `protons.balance` takes the total; testTheBalanceLineCarriesOnlyTheTotal reads it with arguments.
            "desktop.atum.settings.textSize", "desktop.atum.settings.about",
            "src.matrix.settings-copy.copy.display", "src.matrix.settings-copy.copy.notifications",
            "src.matrix.settings-copy.copy.encryptedMessages",
            "src.matrix.model-picker-copy.COPY.subscriptions",
            "src.matrix.security-copy.copies.devicesTitle",
            "src.matrix.moderation-copy.copies.ignoredPeople",
            "src.matrix.moderation-copy.copies.ignoredHow",
            "src.matrix.founder.founder-copy.FOUNDER_COPY.contactTitle",
            "src.matrix.founder.founder-copy.FOUNDER_COPY.name",
            "src.matrix.founder.founder-copy.FOUNDER_COPY.emailSupport",
            "src.matrix.founder.founder-copy.FOUNDER_COPY.emailSubject",
            "src.matrix.legal-copy.copy.legal",
            "src.matrix.mobile-device-copy.mobileDeviceCopy.uiStore",
            // Desktop #190 one index (wave 4n keys and their reuse table).
            "desktop.atum.appView.title", "desktop.atum.settings.appearance",
            "desktop.atum.settings.notifications", "desktop.atum.settings.general",
            "desktop.atum.settings.account", "desktop.atum.account.language",
            "desktop.atum.roster.assistants", "desktop.matrixShell.discover",
            "src.matrix.drive-copy.matrixDriveCopy.title",
            "src.matrix.settings-copy.copy.troubleshooting",
            "shared.matrix-team-space-copy.copy.companySettings",
            "src.matrix.team-space.revamp-copy.copy.people",
            "src.matrix.team-space.revamp-copy.copy.ai",
            "src.matrix.team-space.revamp-copy.copy.billing",
            // AC-4 Drive.
            "src.matrix.drive-copy.matrixDriveCopy.emptyRoot.title",
            "src.matrix.drive-copy.matrixDriveCopy.comingSoonHelp",
            "src.matrix.drive-copy.matrixDriveCopy.status.ready",
            "src.matrix.drive-copy.matrixDriveCopy.empty",
            // P0-iOS-A IgnoredPeopleList error / retry / unignore failure states.
            "src.matrix.conversation-copy.copies.error",
            "src.matrix.moderation-copy.copies.empty",
            "src.matrix.moderation-copy.copies.unignore",
            "src.matrix.security-copy.copies.error",
            "src.matrix.security-copy.copies.retry",
        ]
        for locale in Self.locales {
            for key in keys + SettingsIndexCopyKey.all {
                XCTAssertFalse(try copy.text(key, locale: locale).isEmpty, "\(key) in \(locale)")
            }
            let key = AccountSettingsCopy.balanceKey
            let sample = "1234"
            XCTAssertTrue(try copy.text(key, locale: locale, arguments: [.text(sample)]).contains(sample),
                          "\(key) in \(locale)")
        }
    }

    /// Korean is not one of the export's five locales (`manifest.json`
    /// `locales`, pinned by `scripts/import-design-exports`), so a Korean
    /// device negotiates to English for every screen, the P0-iOS-A ignored
    /// people and retry copy included. Adding `ko` is a catalog-wide export
    /// change, not a per-key edit.
    func testKoreanDeviceNegotiatesToTheEnglishExport() {
        for identifier in ["ko", "ko-KR", "ko_KR"] {
            XCTAssertEqual(LiveDesignLocaleSelection.selectedLocale(preferredLanguages: [identifier],
                                                                    supported: Set(Self.locales)),
                           "en", identifier)
        }
        XCTAssertEqual(LiveDesignLocaleSelection.selectedLocale(preferredLanguages: ["ko-KR", "ja-JP"],
                                                                supported: Set(Self.locales)),
                       "en", "the first preferred language wins, as on every other screen")
    }

    @MainActor
    func testDrivePlacesReadTheDesktopsWordsInAllFiveLocales() throws {
        let design = try LiveDesign()
        let drive = DriveCopy(design: design)
        let recentsKey = "src.matrix.drive-copy.matrixDriveCopy.browser.recents"
        let driveKey = "src.matrix.drive-copy.matrixDriveCopy.browser.drive"
        for locale in Self.locales {
            XCTAssertFalse(try design.copy.text(recentsKey, locale: locale).isEmpty, locale)
            XCTAssertEqual(try design.copy.text(driveKey, locale: locale), "Atum Drive", locale)
        }
        XCTAssertEqual(drive.recents, design.text(recentsKey))
        XCTAssertEqual(drive.driveName, design.text(driveKey))
        XCTAssertEqual(try design.copy.text(recentsKey, locale: "vi"), "Gần đây")
    }

    func testEveryDriveFamilyHasAPhosphorGlyph() {
        for family in DriveFileFamily.allCases {
            XCTAssertNotNil(PhosphorSymbols.aliases[family.glyphAlias], family.rawValue)
        }
    }
}

/// The one Settings sheet's routing (desktop `SETTINGS_ENTRANCES`): the
/// account face opens the index; a screen entrance opens its section; a
/// Screens link hands off to Team Space or Discover and closes Settings.
@MainActor
final class SettingsRouteTests: XCTestCase {
    func testSwitcherSettingsWaitsForItsOwnDismissalAndCurrentMembership() {
        let router = Router()
        router.setSpaceSwitchEnabled(true)
        router.presentSpaceSwitcher()
        let first = router.spaceSwitcherSheet.generation
        XCTAssertFalse(router.openTeamSpaceSettingsFromSwitcher(
            .people, companyID: "anka", observedGeneration: first, confirmedCompanyIDs: []))
        XCTAssertEqual(router.spaceScope, .personal)
        XCTAssertTrue(router.isSpaceSwitcherPresented)
        XCTAssertTrue(router.openTeamSpaceSettingsFromSwitcher(
            .people, companyID: "anka", observedGeneration: first, confirmedCompanyIDs: ["anka"]))
        XCTAssertEqual(router.spaceScope, .company(id: "anka"))
        XCTAssertNil(router.teamSpaceSettingsRequest)
        router.accountSheetDismissed()
        XCTAssertNil(router.teamSpaceSettingsRequest, "the wrong sheet cannot release the request")
        router.spaceSwitcherDismissed(observedGeneration: first, confirmedCompanyIDs: [])
        XCTAssertNil(router.teamSpaceSettingsRequest, "membership was lost during dismissal")
        XCTAssertNil(router.pendingTeamSpaceSettings)
        XCTAssertFalse(router.openTeamSpaceSettingsFromSwitcher(
            .ai, companyID: "other", observedGeneration: first, confirmedCompanyIDs: ["other"]))

        router.presentSpaceSwitcher()
        let second = router.spaceSwitcherSheet.generation
        XCTAssertFalse(router.openTeamSpaceSettingsFromSwitcher(
            .ai, companyID: "other", observedGeneration: first, confirmedCompanyIDs: ["other"]))
        XCTAssertTrue(router.openTeamSpaceSettingsFromSwitcher(
            .people, companyID: "anka", observedGeneration: second, confirmedCompanyIDs: ["anka"]))
        router.spaceSwitcherDismissed(observedGeneration: first, confirmedCompanyIDs: ["anka"])
        XCTAssertNil(router.teamSpaceSettingsRequest)
        router.spaceSwitcherDismissed(observedGeneration: second, confirmedCompanyIDs: ["anka"])
        XCTAssertEqual(router.teamSpaceSettingsRequest?.companyID, "anka")
        XCTAssertEqual(router.teamSpaceSettingsRequest?.tab, .people)
    }

    func testSwitcherSettingsDropsAfterNewNavigationOrAccountReset() {
        for reset in [false, true] {
            let router = Router()
            router.setSpaceSwitchEnabled(true)
            router.presentSpaceSwitcher()
            let generation = router.spaceSwitcherSheet.generation
            XCTAssertTrue(router.openTeamSpaceSettingsFromSwitcher(
                .ai, companyID: "anka", observedGeneration: generation, confirmedCompanyIDs: ["anka"]))
            if reset { router.resetAccountScope() } else { router.claimNavigation() }
            router.spaceSwitcherDismissed(observedGeneration: generation, confirmedCompanyIDs: ["anka"])
            XCTAssertNil(router.teamSpaceSettingsRequest)
            XCTAssertNil(router.pendingTeamSpaceSettings)
        }
    }

    func testTheAccountFaceOpensTheIndexEveryTime() {
        let router = Router()
        router.presentSettings(entrance: .drive)
        let first = router.settingsRouteGeneration
        router.dismissAccount()

        router.presentAccount()
        XCTAssertTrue(router.isAccountPresented)
        XCTAssertEqual(router.settingsRoute, .index)
        XCTAssertGreaterThan(router.settingsRouteGeneration, first, "a repeat ask is a new ask")
    }

    func testAScreenEntranceOpensItsSection() {
        let router = Router()
        for entrance in AccountSettingsRoute.Entrance.allCases {
            router.presentSettings(entrance: entrance)
            XCTAssertTrue(router.isAccountPresented, entrance.rawValue)
            XCTAssertEqual(router.settingsRoute, .entrance(entrance), entrance.rawValue)
        }
        router.presentSettings(.legacy("recovery"))
        XCTAssertEqual(router.settingsRoute, AccountSettingsRoute(section: .privacy, row: .recoveryKey))
    }

    func testTeamSpaceLinkClosesSettingsAndAsksTheCompanySheetOnceSettingsHasDismissed() {
        let router = Router()
        router.openTeamSpace(roomId: "!channel:atum.test")
        router.presentSettings(entrance: .teamSpace)

        router.openTeamSpaceSettings(.ai, companyID: "anka")
        XCTAssertFalse(router.isAccountPresented)
        XCTAssertEqual(router.selectedTab, .teamSpace)
        XCTAssertNil(router.teamSpaceRoomID, "the company sheet opens over the channel list")
        XCTAssertNil(router.teamSpaceSettingsRequest, "nothing presents while Settings is still dismissing")

        router.accountSheetDismissed()
        let request = try? XCTUnwrap(router.teamSpaceSettingsRequest)
        XCTAssertEqual(request?.tab, .ai)
        XCTAssertEqual(request?.companyID, "anka")
        router.teamSpaceSettingsShown(request?.serial ?? 0)
        XCTAssertNil(router.teamSpaceSettingsRequest)
        router.accountSheetDismissed()
        XCTAssertNil(router.teamSpaceSettingsRequest, "a hand-off arms once")

        router.presentSettings(entrance: .teamSpace)
        router.openTeamSpaceSettings(nil, companyID: "anka")
        router.accountSheetDismissed()
        XCTAssertFalse(router.isAccountPresented)
        XCTAssertEqual(router.selectedTab, .teamSpace)
        XCTAssertNil(router.teamSpaceSettingsRequest, "Open Team Space only shows Team Space")
    }

    /// Review r1: from Home with a retained Team Space channel, the live tab
    /// callback would reopen that channel after the root was cleared. The
    /// programmatic transition never calls it, and a late reopen claimed
    /// before the hand-off is stale.
    func testTeamSpaceSettingsFromHomeNeverReopensTheRetainedChannel() {
        let router = Router()
        router.openTeamSpace(roomId: "!channel:atum.test")
        router.showHomeRoot()
        XCTAssertEqual(router.retainedRoomID(for: .teamSpace), "!channel:atum.test")
        var reopened = [String]()
        router.onUserSelectedTab = { tab in
            // AppRoot.configureRouter: a tab return reopens its retained room.
            if let roomID = router.retainedRoomID(for: tab) { reopened.append(roomID) }
        }
        router.presentSettings(entrance: .teamSpace)

        router.openTeamSpaceSettings(.people, companyID: "anka")
        XCTAssertEqual(reopened, [], "the user tab callback ran for a programmatic transition")
        XCTAssertEqual(router.selectedTab, .teamSpace)
        XCTAssertNil(router.teamSpaceRoomID)
        XCTAssertTrue(router.teamSpacePath.isEmpty)
        XCTAssertEqual(router.pushScreen, .other, "Team Space shows its root")
        router.accountSheetDismissed()
        XCTAssertEqual(router.teamSpaceSettingsRequest?.tab, .people)
    }

    /// A hand-off is dropped when anything navigates, the tab changes or the
    /// account changes while Settings is dismissing.
    func testTeamSpaceHandOffIsDroppedWhenItIsNoLongerCurrent() {
        let navigated = Router()
        navigated.openTeamSpaceSettings(.ai, companyID: "anka")
        navigated.open(roomId: "!dm:atum.test")
        navigated.accountSheetDismissed()
        XCTAssertNil(navigated.teamSpaceSettingsRequest, "a notification's room owns the route")

        let switched = Router()
        switched.openTeamSpaceSettings(.ai, companyID: "anka")
        switched.select(tab: .drive)
        switched.accountSheetDismissed()
        XCTAssertNil(switched.teamSpaceSettingsRequest, "the person moved to another tab")

        let signedOut = Router()
        signedOut.openTeamSpaceSettings(.people, companyID: "anka")
        let account = signedOut.accountScopeGeneration
        signedOut.resetAccountScope()
        XCTAssertGreaterThan(signedOut.accountScopeGeneration, account)
        signedOut.accountSheetDismissed()
        XCTAssertNil(signedOut.teamSpaceSettingsRequest, "another account never inherits it")

        let noCompany = Router()
        noCompany.openTeamSpaceSettings(.ai, companyID: nil)
        noCompany.accountSheetDismissed()
        XCTAssertNil(noCompany.teamSpaceSettingsRequest, "a tab needs the company it belongs to")

        let stale = Router()
        stale.openTeamSpaceSettings(.ai, companyID: "anka")
        stale.accountSheetDismissed()
        let first = stale.teamSpaceSettingsRequest?.serial ?? 0
        stale.openTeamSpaceSettings(.people, companyID: "anka")
        stale.accountSheetDismissed()
        stale.teamSpaceSettingsShown(first)
        XCTAssertEqual(stale.teamSpaceSettingsRequest?.tab, .people, "a stale answer leaves the newer request")
    }

    /// REL-B1: with Team Space hidden no route, tab choice, cold stage or
    /// Settings hand-off selects it. Hiding it while it is shown lands on
    /// Chats with nothing left behind; showing it again restores every route.
    func testHiddenTeamSpaceIsNeverADestination() {
        let router = Router()
        router.setTeamSpaceHidden(true)
        XCTAssertTrue(router.hidesTeamSpace)
        router.select(tab: .teamSpace)
        XCTAssertEqual(router.selectedTab, .home, "the bar has no Team Space tab")
        router.showTeamSpaceRoot()
        XCTAssertEqual(router.selectedTab, .home, "a board link or route")
        router.openTeamSpace(roomId: "!channel:atum.test")
        XCTAssertEqual(router.selectedTab, .home, "a company room")
        XCTAssertNil(router.teamSpaceRoomID)
        router.stageColdTeamSpaceRoom(roomID: "!channel:atum.test")
        XCTAssertEqual(router.selectedTab, .home, "a cold notification")
        XCTAssertTrue(router.teamSpacePath.isEmpty)
        router.presentSettings(entrance: .chat)
        router.openTeamSpaceSettings(.ai, companyID: "anka")
        router.accountSheetDismissed()
        XCTAssertNil(router.teamSpaceSettingsRequest)
        XCTAssertEqual(router.selectedTab, .home)

        let shown = Router()
        shown.openTeamSpace(roomId: "!channel:atum.test")
        shown.openTeamSpaceSettings(.ai, companyID: "anka")
        XCTAssertEqual(shown.selectedTab, .teamSpace)
        shown.setTeamSpaceHidden(true)
        XCTAssertEqual(shown.selectedTab, .home, "beta turned off while Team Space was on screen")
        XCTAssertNil(shown.teamSpaceRoomID)
        XCTAssertTrue(shown.teamSpacePath.isEmpty)
        shown.accountSheetDismissed()
        XCTAssertNil(shown.teamSpaceSettingsRequest, "no hand-off survives the gate")

        shown.setTeamSpaceHidden(false)
        shown.select(tab: .teamSpace)
        XCTAssertEqual(shown.selectedTab, .teamSpace, "a beta account keeps the tab")
        shown.openTeamSpace(roomId: "!channel:atum.test")
        XCTAssertEqual(shown.teamSpaceRoomID, "!channel:atum.test")
    }

    /// REL-B1: the bar draws three tabs without beta features, four with.
    func testBarOrderDropsTeamSpaceOnlyWhenHidden() {
        XCTAssertEqual(Router.Tab.barOrder(showingTeamSpace: false), [.home, .drive, .store])
        XCTAssertEqual(Router.Tab.barOrder(showingTeamSpace: true), [.home, .drive, .store, .teamSpace])
    }

    /// RD-5 (A1/A10): a company space draws no personal Drive or Discover,
    /// and no voice mark. REQ-TEAMSPACE-BOTTOM-NAV-WORK-01: it draws the
    /// company's own pages instead, Chats first; with no pages reported it
    /// is Chats alone, as before.
    func testCompanySpaceBarIsChatsThenTheCompanyPages() {
        for showingTeamSpace in [false, true] {
            XCTAssertEqual(Router.Tab.barOrder(showingTeamSpace: showingTeamSpace, showingPersonalTabs: false),
                           [.home])
            XCTAssertEqual(Router.Tab.barOrder(showingTeamSpace: showingTeamSpace, showingPersonalTabs: false,
                                               companyPages: CompanySpaceTabs.ids(marketplaceAvailable: false)),
                           [.home, .companyBoard])
        }
        XCTAssertEqual(RootTabSlot.slotOrder(showingTeamSpace: false, showingVoiceHero: false,
                                             showingPersonalTabs: false),
                       [.destination(.home)])
        let all = CompanySpaceTabs.ids(marketplaceAvailable: true, workAvailable: true)
        XCTAssertEqual(RootTabSlot.slotOrder(showingTeamSpace: false, showingVoiceHero: false,
                                             showingPersonalTabs: false, companyPages: all),
                       [.destination(.home), .destination(.companyWork), .destination(.companyBoard),
                        .destination(.companyMarketplace)])
        XCTAssertEqual(RootTabSlot.slotOrder(showingTeamSpace: false, showingVoiceHero: false,
                                             showingPersonalTabs: false, companyPages: all).map(\.identifier),
                       ["chats", "company.work", "company.board", "company.marketplace"])
        XCTAssertEqual(Router.Tab.barOrder(showingTeamSpace: false, showingPersonalTabs: false,
                                           companyPages: CompanySpaceTabs.ids(marketplaceAvailable: true)),
                       [.home, .companyBoard, .companyMarketplace], "no Work without its capability")
        XCTAssertEqual(Router.Tab.barOrder(showingTeamSpace: false, showingPersonalTabs: false,
                                           companyPages: CompanySpaceTabs.ids(marketplaceAvailable: false,
                                                                              workAvailable: true)),
                       [.home, .companyWork, .companyBoard], "no Marketplace without the Store's answer")
        // Personal never draws a company page, whatever the company reports.
        XCTAssertEqual(Router.Tab.barOrder(showingTeamSpace: false, companyPages: all), [.home, .drive, .store])
    }

    /// Slice C: one ordered source for the drawn slots and their pinned
    /// `phone.tab.*` identifiers. The hero is the true centre of four
    /// destinations, the trailing end-cap of three, and absent without a
    /// capture action (exactly `barOrder`).
    func testSlotOrderPlacesTheVoiceHeroForBothTeamSpaceGates() {
        XCTAssertEqual(RootTabSlot.slotOrder(showingTeamSpace: true, showingVoiceHero: true),
                       [.destination(.home), .destination(.drive), .voiceCapture,
                        .destination(.store), .destination(.teamSpace)])
        XCTAssertEqual(RootTabSlot.slotOrder(showingTeamSpace: false, showingVoiceHero: true),
                       [.destination(.home), .destination(.drive), .destination(.store), .voiceCapture])
        for showingTeamSpace in [false, true] {
            XCTAssertEqual(RootTabSlot.slotOrder(showingTeamSpace: showingTeamSpace, showingVoiceHero: false),
                           Router.Tab.barOrder(showingTeamSpace: showingTeamSpace).map(RootTabSlot.destination),
                           "no hero leaves the bar as it was")
        }
        XCTAssertEqual(RootTabSlot.slotOrder(showingTeamSpace: true, showingVoiceHero: true).map(\.identifier),
                       ["chats", "drive", "voiceCapture", "store", "team_space"])
        XCTAssertEqual(RootTabSlot.slotOrder(showingTeamSpace: false, showingVoiceHero: true).map(\.identifier),
                       ["chats", "drive", "store", "voiceCapture"])
        // `Router.Tab` stays destination-only: the hero is never a tab.
        XCTAssertEqual(Router.Tab.barOrder(showingTeamSpace: true).count, 4)
    }

    /// REQ-MOBILE-WORK-GRAFT-NAV-01: Personal Work sits right after Chats, as
    /// on the desktop; with the hero it is `Chats · Work · ● · Drive ·
    /// Discover`, and the trailing mark closes the bar after Discover.
    func testPersonalWorkSitsRightAfterChats() {
        XCTAssertEqual(Router.Tab.barOrder(showingTeamSpace: false, showingWork: true),
                       [.home, .work, .drive, .store])
        XCTAssertEqual(Router.Tab.barOrder(showingTeamSpace: true, showingWork: true),
                       [.home, .drive, .store, .teamSpace], "A3: never five destinations")
        XCTAssertEqual(RootTabSlot.slotOrder(showingTeamSpace: false, showingVoiceHero: true,
                                             showingWork: true).map(\.identifier),
                       ["chats", "work", "voiceCapture", "drive", "store"])
        XCTAssertEqual(RootTabSlot.slotOrder(showingTeamSpace: false, showingVoiceHero: true,
                                             placement: .trailing, showingWork: true).map(\.identifier),
                       ["chats", "work", "drive", "store", "voiceCapture"])
        XCTAssertEqual(RootTabSlot.slotOrder(showingTeamSpace: false, showingVoiceHero: false,
                                             showingWork: true).map(\.identifier),
                       ["chats", "work", "drive", "store"])
    }

    /// REQ-MOBILE-WORK-GRAFT-NAV-01: Work (personal and company) is the
    /// Phosphor laptop, Light at rest and Fill when selected; the legacy Team
    /// Space tab keeps the briefcase.
    func testWorkTabsDrawTheLaptopAndTeamSpaceTheBriefcase() {
        for tab in [Router.Tab.work, .companyWork] {
            XCTAssertEqual(RootTabGlyph.glyph(for: tab, selected: false), .laptop)
            XCTAssertEqual(RootTabGlyph.glyph(for: tab, selected: true), .laptopFilled)
        }
        XCTAssertEqual(RootTabGlyph.glyph(for: .teamSpace, selected: false), .briefcase)
        XCTAssertEqual(RootTabGlyph.glyph(for: .teamSpace, selected: true), .briefcaseFilled)
        XCTAssertEqual(PhosphorSymbols.aliases[AtumGlyph.laptop.rawValue], "ph.laptop")
        XCTAssertEqual(PhosphorSymbols.aliases[AtumGlyph.laptopFilled.rawValue], "ph.laptop.fill")
    }

    /// REQ-HERO-ATUM-MARK-GLASS-01: the hero's face is the Eclipse medallion
    /// at its full side in every cut, original-rendered so the bar never tints
    /// it, and its core is the brand tile, not a flat ink disc. The mark (and
    /// the spark at its upper right) stays inside the body for every cut,
    /// renders contrasting ivory & dark eclipse pixels inside the medallion,
    /// and returns nil (never a blank medallion) when the mark asset is missing.
    func testVoiceHeroMedallionIsTheOriginalRenderedEclipseInEveryCut() throws {
        let side: CGFloat = 36
        for dark in [false, true] {
            for solid in [false, true] {
                XCTAssertNil(
                    AtumBrandTile.heroMedallion(side: side, dark: dark, solid: solid, markImage: nil),
                    "missing AtumEclipseMark must return nil instead of a blank medallion (dark \(dark) solid \(solid))"
                )
                let image = try XCTUnwrap(
                    AtumBrandTile.heroMedallion(side: side, dark: dark, solid: solid),
                    "dark \(dark) solid \(solid)"
                )
                XCTAssertEqual(image.size, CGSize(width: side, height: side), "dark \(dark) solid \(solid)")
                XCTAssertEqual(image.renderingMode, .alwaysOriginal, "dark \(dark) solid \(solid)")
                let body = AtumBrandTile.heroBodyRadius(side: side, dark: dark, solid: solid)
                XCTAssertLessThan(body, side / 2)
                // The spark reaches 29.5 of the mark's 32 half-side.
                XCTAssertLessThan(body * AtumBrandTile.heroMarkScale * 29.5 / 32, body)

                // Verify real rasterized interior pixels contain both bright ivory crescent/spark
                // and dark obsidian eclipse pixels strictly inside the medallion body (excluding rim/corona).
                let cgImage = try XCTUnwrap(image.cgImage, "dark \(dark) solid \(solid)")
                let width = cgImage.width
                let height = cgImage.height
                XCTAssertGreaterThan(width, 0)
                XCTAssertGreaterThan(height, 0)
                var pixels = [UInt8](repeating: 0, count: width * height * 4)
                let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
                let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
                guard let context = CGContext(
                    data: &pixels,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                ) else {
                    XCTFail("Could not create sRGB RGBA bitmap context")
                    return
                }
                context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

                let scale = CGFloat(width) / side
                let centerX = CGFloat(width) / 2
                let centerY = CGFloat(height) / 2
                let interiorRadius = body * 0.82 * scale
                let interiorRadiusSquared = interiorRadius * interiorRadius
                var brightIvoryPixels = 0
                var darkEclipsePixels = 0

                for y in 0..<height {
                    for x in 0..<width {
                        let dx = (CGFloat(x) + 0.5) - centerX
                        let dy = (CGFloat(y) + 0.5) - centerY
                        guard dx * dx + dy * dy <= interiorRadiusSquared else { continue }
                        let offset = (y * width + x) * 4
                        let r = pixels[offset]
                        let g = pixels[offset + 1]
                        let b = pixels[offset + 2]
                        let a = pixels[offset + 3]
                        guard a >= 200 else { continue }
                        if r >= 180 && g >= 180 && b >= 180 {
                            brightIvoryPixels += 1
                        } else if r <= 75 && g <= 75 && b <= 75 {
                            darkEclipsePixels += 1
                        }
                    }
                }
                XCTAssertGreaterThan(
                    brightIvoryPixels, 0,
                    "AtumEclipseMark ivory crescent/spark missing inside medallion (dark \(dark) solid \(solid))"
                )
                XCTAssertGreaterThan(
                    darkEclipsePixels, 0,
                    "AtumEclipseMark obsidian eclipse core missing inside medallion (dark \(dark) solid \(solid))"
                )
            }
        }
    }

    /// Slice C: a hero tap runs the capture and leaves `Router` alone. No
    /// selection, no pop, no Home scroll-to-top, no claimed navigation (an
    /// in-flight room open survives), no tab callback.
    @MainActor
    func testVoiceHeroSelectionNeverTouchesTheRouter() {
        let router = Router()
        var userSelections: [Router.Tab] = []
        var homeRetaps = 0
        router.onUserSelectedTab = { userSelections.append($0) }
        router.onHomeRootRetap = { homeRetaps += 1 }
        var captures = 0

        // Home at its root: a re-tap would scroll the roster to its top.
        let generation = router.navigationGeneration
        RootTabSelection.select(.voiceCapture, router: router) { captures += 1 }
        XCTAssertEqual(captures, 1)
        XCTAssertEqual(router.selectedTab, .home)
        XCTAssertEqual(homeRetaps, 0, "the hero scrolled Home to its top")
        XCTAssertEqual(router.navigationGeneration, generation, "the hero claimed navigation")

        // Store with a pushed page: a re-tap would pop it.
        router.openStorePurchasedFromSettings()
        XCTAssertEqual(router.selectedTab, .store)
        XCTAssertEqual(router.storePath.count, 1)
        userSelections.removeAll()
        let pushed = router.navigationGeneration
        RootTabSelection.select(.voiceCapture, router: router) { captures += 1 }
        XCTAssertEqual(captures, 2)
        XCTAssertEqual(router.selectedTab, .store)
        XCTAssertEqual(router.storePath.count, 1, "the hero popped the selected tab")
        XCTAssertEqual(router.navigationGeneration, pushed)
        XCTAssertEqual(userSelections, [])

        // A destination still goes through `Router.select(tab:)`.
        RootTabSelection.select(.destination(.home), router: router) { captures += 1 }
        XCTAssertEqual(router.selectedTab, .home)
        XCTAssertEqual(userSelections, [.home])
        XCTAssertEqual(captures, 2)
    }

    /// Slice C: one tap, one capture, even when the UIKit refusal and the
    /// binding guard both report it in the same run-loop turn.
    @MainActor
    func testVoiceHeroTapFiresOncePerTurn() async {
        let tap = VoiceHeroTap()
        var captures = 0
        tap.fire { captures += 1 }
        tap.fire { captures += 1 }
        XCTAssertEqual(captures, 1)
        tap.fire(nil)
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(50))
        tap.fire { captures += 1 }
        XCTAssertEqual(captures, 2, "a later tap fires again")
    }

    func testDiscoverPurchasedClosesSettingsOnDiscoversOwnList() {
        let router = Router()
        router.presentSettings(entrance: .discover)
        router.openStorePurchasedFromSettings()
        XCTAssertFalse(router.isAccountPresented)
        XCTAssertEqual(router.selectedTab, .store)
        XCTAssertEqual(router.storePath.count, 1)
    }

    func testASignedOutAccountLeavesNoRouteBehind() {
        let router = Router()
        router.presentSettings(AccountSettingsRoute(section: .privacy, row: .recoveryKey))
        router.openTeamSpaceSettings(.people, companyID: "anka")
        router.accountSheetDismissed()
        router.presentSettings(entrance: .chat)

        router.resetAccountScope()
        XCTAssertFalse(router.isAccountPresented)
        XCTAssertEqual(router.settingsRoute, .index)
        XCTAssertNil(router.teamSpaceSettingsRequest)
        XCTAssertNil(router.pendingTeamSpaceSettings)
    }
}

/// P0-iOS-A: `IgnoredPeopleLoad` / `IgnoredPeopleController` never collapse a
/// failed read into an empty list and surface unignore failures cleanly.
@MainActor
final class IgnoredPeopleLoadTests: XCTestCase {
    func testNilReadTransitionsToFailedNeverEmpty() async {
        let controller = IgnoredPeopleController()
        XCTAssertEqual(controller.loadState, .loading)

        await controller.load(using: { nil })
        XCTAssertEqual(controller.loadState, .failed)
        XCTAssertNotEqual(controller.loadState, .loaded([]))
    }

    func testUnavailableReaderTransitionsToFailed() async {
        let controller = IgnoredPeopleController()
        await controller.load(using: nil)
        XCTAssertEqual(controller.loadState, .failed)
    }

    func testConfirmedEmptyReadTransitionsToLoadedEmpty() async {
        let controller = IgnoredPeopleController()
        await controller.load(using: { [] })
        XCTAssertEqual(controller.loadState, .loaded([]))
    }

    func testRetryTransitionsFailedToLoadingToLoaded() async {
        let controller = IgnoredPeopleController()
        await controller.load(using: { nil })
        XCTAssertEqual(controller.loadState, .failed)

        let expected = [
            IgnoredPerson(userID: "@lan:atum.test", name: "Lan"),
            IgnoredPerson(userID: "@minh:atum.test", name: nil),
        ]

        var observedMidFlightState: IgnoredPeopleLoad?
        await controller.load(using: {
            observedMidFlightState = controller.loadState
            return expected
        })

        XCTAssertEqual(observedMidFlightState, .loading)
        XCTAssertEqual(controller.loadState, .loaded(expected))
    }

    func testUnignoreFailurePreservesListAndSetsFlagThenSuccessRemovesAndClears() async {
        let lan = IgnoredPerson(userID: "@lan:atum.test", name: "Lan")
        let minh = IgnoredPerson(userID: "@minh:atum.test", name: "Minh")
        let controller = IgnoredPeopleController()
        await controller.load(using: { [lan, minh] })
        XCTAssertEqual(controller.loadState, .loaded([lan, minh]))
        XCTAssertFalse(controller.unignoreFailed)

        var recordedCalls: [(String, Bool)] = []
        let failedResult = await controller.unignore(lan, using: { userID, ignored in
            recordedCalls.append((userID, ignored))
            return false
        })

        XCTAssertFalse(failedResult)
        XCTAssertNil(controller.workingUserID)
        XCTAssertTrue(controller.unignoreFailed)
        XCTAssertEqual(controller.loadState, .loaded([lan, minh]))

        let succeededResult = await controller.unignore(lan, using: { userID, ignored in
            recordedCalls.append((userID, ignored))
            return true
        })

        XCTAssertTrue(succeededResult)
        XCTAssertNil(controller.workingUserID)
        XCTAssertFalse(controller.unignoreFailed)
        XCTAssertEqual(controller.loadState, .loaded([minh]))
        XCTAssertEqual(recordedCalls.count, 2)
        XCTAssertEqual(recordedCalls[0].0, "@lan:atum.test")
        XCTAssertFalse(recordedCalls[0].1)
        XCTAssertEqual(recordedCalls[1].0, "@lan:atum.test")
        XCTAssertFalse(recordedCalls[1].1)
    }
}

/// REQ-TEAMSPACE-BOTTOM-NAV-WORK-01: a company space's pages are the bar's own
/// tabs. Chats stays `.home` on `teamSpacePath`, so company rooms (a push, a
/// channel tap) land on Chats; Board, Work and Marketplace keep their own
/// stacks; a page the company lacks falls back to Chats; Personal never holds
/// a company page; the voice mark stays personal-only (A10).
@MainActor
final class TeamSpaceBottomNavTests: XCTestCase {
    private func companyRouter(_ id: String = "anka") -> Router {
        let router = Router()
        router.setSpaceSwitchEnabled(true)
        router.selectSpace(.company(id: id), confirmedCompanyIDs: ["anka", "studio"])
        XCTAssertEqual(router.spaceScope, .company(id: id))
        return router
    }

    func testTheCompanyPagesMapOntoTheirTabs() {
        XCTAssertEqual(CompanySpaceTab.allCases.map(Router.Tab.company),
                       [.home, .companyBoard, .companyWork, .companyMarketplace])
        XCTAssertEqual(CompanySpaceTab.allCases.map { Router.Tab.company($0).companyPage },
                       [nil, .board, .work, .marketplace])
        for tab in [Router.Tab.home, .drive, .store, .teamSpace, .work] {
            XCTAssertNil(tab.companyPage, "\(tab) is not a company page")
        }
    }

    func testCompanyPagesAreSelectableOnlyInACompanySpace() {
        let personal = Router()
        personal.setSpaceSwitchEnabled(true)
        personal.select(tab: .companyBoard)
        XCTAssertEqual(personal.selectedTab, .home, "Personal has no Board tab")
        let legacy = Router()
        legacy.select(tab: .companyMarketplace)
        XCTAssertEqual(legacy.selectedTab, .home, "the legacy bar keeps its pages under the strip")

        let router = companyRouter()
        for tab in [Router.Tab.companyBoard, .companyWork, .companyMarketplace, .home] {
            router.select(tab: tab)
            XCTAssertEqual(router.selectedTab, tab)
        }
        XCTAssertFalse(router.allowsWorkTabSelection, "the personal Work tab stays personal")
    }

    func testEachCompanyPageKeepsItsStackAndARetapPopsOnlyThatOne() {
        let router = companyRouter()
        router.openTeamSpace(roomId: "!general:atum.test", companyID: "anka", confirmedCompanyIDs: ["anka"])
        router.select(tab: .companyWork)
        router.companyWorkPath.append("thread")
        router.select(tab: .companyBoard)
        XCTAssertEqual(router.teamSpacePath.count, 1, "Chats keeps its channel")
        XCTAssertEqual(router.companyWorkPath.count, 1, "Work keeps its thread")
        router.select(tab: .companyWork)
        router.select(tab: .companyWork)
        XCTAssertTrue(router.companyWorkPath.isEmpty, "a re-tap pops Work to its root")
        XCTAssertEqual(router.teamSpacePath.count, 1, "a re-tap of Work leaves Chats alone")
        router.select(tab: .home)
        router.select(tab: .home)
        XCTAssertTrue(router.teamSpacePath.isEmpty, "a re-tap pops Chats to the channel list")
        XCTAssertNil(router.teamSpaceRoomID)
    }

    func testAPushOrChannelOpenFromAnotherPageLandsOnChats() {
        let router = companyRouter()
        router.select(tab: .companyMarketplace)
        XCTAssertEqual(router.pushScreen, .other, "no chat is on screen on Marketplace")
        XCTAssertNil(router.activeRoomID)
        XCTAssertFalse(router.isViewingCompanyChats)
        router.openTeamSpace(roomId: "!general:atum.test", companyID: "anka", confirmedCompanyIDs: ["anka"])
        XCTAssertEqual(router.selectedTab, .home)
        XCTAssertEqual(router.teamSpaceRoomID, "!general:atum.test")
        XCTAssertEqual(router.pushScreen, .chat(roomID: "!general:atum.test"))
        router.select(tab: .companyBoard)
        XCTAssertNil(router.activeRoomID, "Board shows no room")
        XCTAssertTrue(router.stageColdTeamSpaceRoom(roomID: "!design:atum.test", companyID: "anka",
                                                    confirmedCompanyIDs: ["anka"]))
        XCTAssertEqual(router.selectedTab, .home, "a cold notification opens on Chats")
        XCTAssertEqual(router.teamSpaceRoomID, "!design:atum.test")
    }

    func testABoardLinkOpensTheBoardTabAndKeepsTheChannelUnderChats() {
        let router = companyRouter()
        router.openTeamSpace(roomId: "!general:atum.test", companyID: "anka", confirmedCompanyIDs: ["anka"])
        XCTAssertTrue(router.showCompanyPage(.board, companyID: "anka", confirmedCompanyIDs: ["anka"]))
        XCTAssertEqual(router.selectedTab, .companyBoard)
        XCTAssertEqual(router.teamSpacePath.count, 1, "the channel the link was in stays under Chats")
        XCTAssertEqual(router.teamSpaceRoomID, "!general:atum.test")

        // Another company's board: that company becomes the scope, A's stack goes.
        XCTAssertTrue(router.showCompanyPage(.board, companyID: "studio", confirmedCompanyIDs: ["anka", "studio"]))
        XCTAssertEqual(router.spaceScope, .company(id: "studio"))
        XCTAssertEqual(router.selectedTab, .companyBoard)
        XCTAssertTrue(router.teamSpacePath.isEmpty)
        XCTAssertNil(router.teamSpaceRoomID)

        // From Personal, too; an unconfirmed company moves nothing.
        router.selectSpace(.personal)
        XCTAssertEqual(router.selectedTab, .home)
        XCTAssertFalse(router.showCompanyPage(.board, companyID: "gone", confirmedCompanyIDs: ["anka"]))
        XCTAssertEqual(router.spaceScope, .personal)
        XCTAssertTrue(router.showCompanyPage(.board, companyID: "anka", confirmedCompanyIDs: ["anka"]))
        XCTAssertEqual(router.spaceScope, .company(id: "anka"))
        XCTAssertEqual(router.selectedTab, .companyBoard)

        // Without space switching (the legacy tab) the router never opens a company page tab.
        let legacy = Router()
        XCTAssertFalse(legacy.showCompanyPage(.board, companyID: "anka", confirmedCompanyIDs: ["anka"]))
        XCTAssertEqual(legacy.selectedTab, .home)
    }

    func testAPageTheCompanyLacksFallsBackToChats() {
        let router = companyRouter()
        router.select(tab: .companyMarketplace)
        router.reconcileCompanyPages(CompanySpaceTabs.ids(marketplaceAvailable: true))
        XCTAssertEqual(router.selectedTab, .companyMarketplace, "a page the company has stays")
        router.reconcileCompanyPages(CompanySpaceTabs.ids(marketplaceAvailable: false))
        XCTAssertEqual(router.selectedTab, .home, "no Marketplace: Chats, never a blank tab")

        router.select(tab: .companyWork)
        router.companyWorkPath.append("thread")
        router.reconcileCompanyPages(CompanySpaceTabs.ids(marketplaceAvailable: true, workAvailable: false))
        XCTAssertEqual(router.selectedTab, .home, "Work hidden: Chats")
        XCTAssertTrue(router.companyWorkPath.isEmpty, "the hidden page's stack goes with it")

        router.select(tab: .companyBoard)
        router.reconcileCompanyPages(CompanySpaceTabs.ids(marketplaceAvailable: false))
        XCTAssertEqual(router.selectedTab, .companyBoard, "Board is in every company")
    }

    func testSwitchingCompaniesKeepsAPageAndPersonalNeverHoldsOne() {
        let router = companyRouter()
        router.select(tab: .companyBoard)
        router.companyBoardPath.append("card")
        router.selectSpace(.company(id: "studio"), confirmedCompanyIDs: ["anka", "studio"])
        XCTAssertEqual(router.selectedTab, .companyBoard, "company A → B keeps Board")
        XCTAssertTrue(router.companyBoardPath.isEmpty, "A's Board stack does not cross into B")

        router.select(tab: .companyMarketplace)
        router.selectSpace(.personal)
        XCTAssertEqual(router.selectedTab, .home, "Personal falls back to Chats")
        XCTAssertNil(router.selectedTab.companyPage)
        router.selectSpace(.company(id: "anka"), confirmedCompanyIDs: ["anka", "studio"])
        XCTAssertEqual(router.selectedTab, .home, "entering a company from Personal opens Chats")

        router.select(tab: .companyWork)
        router.setSpaceSwitchEnabled(false)
        XCTAssertEqual(router.selectedTab, .home, "turning space switching off leaves no company page")
        XCTAssertEqual(router.spaceScope, .personal)
    }

    func testLosingTheCompanyOrTheAccountLeavesNoCompanyPage() {
        let revoked = companyRouter()
        revoked.select(tab: .companyBoard)
        revoked.reconcileSpaceScope(confirmedCompanyIDs: [])
        XCTAssertEqual(revoked.spaceScope, .personal)
        XCTAssertEqual(revoked.selectedTab, .home)

        let hidden = companyRouter()
        hidden.select(tab: .companyMarketplace)
        hidden.setTeamSpaceHidden(true)
        XCTAssertEqual(hidden.selectedTab, .home)

        let reset = companyRouter()
        reset.select(tab: .companyWork)
        reset.companyWorkPath.append("thread")
        reset.resetAccountScope()
        XCTAssertEqual(reset.selectedTab, .home)
        XCTAssertTrue(reset.companyWorkPath.isEmpty)
    }

    /// A10: the company bar never offers recording, from any page.
    func testTheVoiceMarkStaysPersonalOnly() {
        let router = companyRouter()
        for tab in [Router.Tab.home, .companyBoard, .companyWork, .companyMarketplace] {
            router.select(tab: tab)
            XCTAssertFalse(router.presentVoiceMarkChooser(), "no chooser on \(tab)")
        }
        XCTAssertEqual(SpaceCapturePolicy.evaluate(scope: router.spaceScope, entryPoint: .inApp),
                       .refused(.companySpaceRecordingDisabled))
    }
}
