import AtumChat
import XCTest

/// Store acquisition over the scripted synthetic `StoreCommerceAPI`
/// (`App/Debug/StoreScriptedCommerce.swift`). No client, account or Protons
/// are involved; the host keeps every write in memory.
final class StoreCommerceUITests: TranscriptUITestCase {

    /// Long copy can't be an XCUIElementQuery subscript (identifier length cap).
    @MainActor
    private func text(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label == %@", label)).firstMatch
    }
    private static let ax5Size = "UICTContentSizeCategoryAccessibilityXXXL"
    private static let delivered = "Sản phẩm đã sẵn sàng sử dụng."
    private static let insufficient = "Không đủ Proton để mua mục này."
    private static let uncertain = "Cửa hàng chưa trả lời nên chưa biết Proton của bạn đã bị trừ hay chưa. Bấm Kiểm tra trạng thái trước khi mua lại: nếu đã thành công bạn sẽ thấy ngay, nếu chưa thì bạn không bị trừ."
    private static let owned = "Đã sở hữu"
    private static let topUpComplete = "Proton của bạn đã sẵn sàng."
    private static let skillOwned = "Trợ lý này đã có kỹ năng."
    private static let purchasesClosed = "Chưa thể mua hàng"
    private static let renewalCancelled = "Đã hủy gia hạn. Quyền truy cập còn đến ngày hiển thị."
    /// `desktop.atum.discover.comingSoon` in Vietnamese.
    private static let comingSoon = "Sắp có"
    private static let withoutBeta = ["-AtumScriptedBetaFeatures", "NO"]
    private enum ScriptedIDs {
        static let mai = "20000000-0000-4000-8000-0000000000a1"
        static let lanAgent = "20000000-0000-4000-8000-0000000000b1"
    }

    /// HDR2: Discover's catalog and an item sheet keep the soft top edge.
    @MainActor
    func testCatalogAndItemSheetKeepTheSoftTopEdge() {
        let app = launchStore("store.acquire", extra: Self.scrollEdgeProbeArguments(probeFolder))
        XCTAssertTrue(element(app, "store.catalog").waitForExistence(timeout: 15))
        assertSoftTopEdges("store-catalog", in: app, probe: probeFolder, requiresScrollView: true)
        openItem("pet/gigi", in: app)
        assertSoftTopEdges("store-item-sheet", in: app, probe: probeFolder)
    }

    @MainActor
    func testDetailReviewConfirmSucceedsOnce() {
        let app = launchStore("store.acquire")
        openItem("pet/gigi", in: app)
        let acquire = element(app, "store.detail.acquire")
        XCTAssertTrue(acquire.waitForExistence(timeout: 5))
        XCTAssertEqual(acquire.label, "Nhận · 90 Proton")
        XCTAssertTrue(element(app, "store.detail.balance").exists, "the fresh balance sits under the price")
        assertNoTopUp(app)
        keepScreenshot("U-Store-1-detail-light-vi", of: app)

        acquire.tap()
        XCTAssertTrue(element(app, "store.review").waitForExistence(timeout: 3))
        XCTAssertTrue(element(app, "store.review.price").label.contains("90 Proton"))
        let balance = element(app, "store.review.balance").label
        XCTAssertTrue(balance.contains("120 Proton"), "current balance missing: \(balance)")
        XCTAssertTrue(balance.contains("30 Proton"), "resulting balance missing: \(balance)")
        keepScreenshot("U-Store-2-review-light-vi", of: app)

        let confirm = element(app, "store.review.confirm")
        confirm.tap()
        // A second press while the first write works must not send again. The
        // write may already have finished and removed the button, so press the
        // same point from one snapshot instead of re-querying it.
        if let frame = try? confirm.snapshot().frame, !frame.isEmpty {
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
        }
        XCTAssertTrue(text(app, Self.delivered).waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "store.review.confirm").exists)
        keepScreenshot("U-Store-3-success-light-vi", of: app)
        element(app, "store.review.done").tap()

        XCTAssertTrue(element(app, "store.catalog").waitForExistence(timeout: 3))
        let row = element(app, "store.item.pet/gigi")
        XCTAssertTrue(row.waitForExistence(timeout: 3))
        XCTAssertTrue(row.label.contains(Self.owned), "row should say Owned: \(row.label)")

        element(app, "store.purchased.entry").tap()
        XCTAssertTrue(element(app, "store.purchased").waitForExistence(timeout: 3))
        let records = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "store.purchased.purchase."))
        XCTAssertTrue(records.firstMatch.waitForExistence(timeout: 3))
        XCTAssertEqual(records.count, 1, "single-flight confirm recorded more than one purchase")
    }

    @MainActor
    func testRevokingBetaWhileSkillReviewIsOpenRemovesConfirm() throws {
        try FileManager.default.createDirectory(at: probeFolder, withIntermediateDirectories: true)
        let revoke = probeFolder.appendingPathComponent("revoke-beta")
        let app = launchStore("store.acquire",
                              extra: ["-AtumUITestBetaRevocationFile", revoke.path] + probeArguments)
        openItem("skill/nova", in: app)
        let acquire = element(app, "store.detail.acquire")
        XCTAssertTrue(acquire.waitForExistence(timeout: 10))
        acquire.tap()
        let confirm = element(app, "store.review.confirm")
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertTrue(confirm.isEnabled)

        try Data().write(to: revoke, options: .atomic)
        let soon = element(app, "store.detail.soon")
        XCTAssertTrue(soon.waitForExistence(timeout: 10))
        XCTAssertEqual(soon.label, Self.comingSoon)
        XCTAssertFalse(soon.isEnabled)
        XCTAssertFalse(confirm.exists)
        XCTAssertFalse(element(app, "topup.entry").exists)
        element(app, "store.review.back").tap()
        XCTAssertTrue(element(app, "store.sheet").waitForExistence(timeout: 5))
        XCTAssertTrue(soon.exists)
        XCTAssertFalse(acquire.exists)
        XCTAssertTrue(probeLines("store-actions.txt").isEmpty)
    }

    @MainActor
    func testWithoutBetaPendingSkillForAnotherAssistantOpensPurchased() {
        let app = launchStore("store.acquire", extra: Self.withoutBeta + ["-AtumScriptedOtherAssistantPending"])
        openItem("skill/nova", in: app)
        XCTAssertTrue(element(app, "store.detail.status").waitForExistence(timeout: 10))
        XCTAssertFalse(element(app, "store.detail.soon").exists)
        let purchased = element(app, "store.detail.purchased")
        XCTAssertTrue(purchased.waitForExistence(timeout: 5))
        purchased.tap()
        XCTAssertTrue(element(app, "store.purchased").waitForExistence(timeout: 10))
        XCTAssertTrue(element(app, "store.purchased.purchase.50000000-0000-4000-8000-000000000003").exists)
    }

    @MainActor
    /// Short of Protons (lane 4 D14): the item offers the in-app top-up; a
    /// credited pack returns with Continue to the item, which can now be got.
    func testInsufficientBalanceTopsUpThenContinuesToTheItem() {
        let app = launchStore("store.insufficient")
        openItem("pet/gigi", in: app)
        XCTAssertTrue(text(app, Self.insufficient).waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "store.detail.balance").exists)
        XCTAssertFalse(element(app, "store.detail.acquire").exists, "no acquire action without the balance")
        let topUp = element(app, "topup.entry")
        XCTAssertTrue(topUp.waitForExistence(timeout: 3))
        XCTAssertEqual(topUp.label, "Nạp Proton")
        keepScreenshot("U-Store-4-insufficient-light-vi", of: app)

        topUp.tap()
        XCTAssertTrue(element(app, "topup.sheet").waitForExistence(timeout: 5))
        let buy = element(app, "topup.buy.com.atum.mobile.protons.100k")
        XCTAssertTrue(buy.waitForExistence(timeout: 5))
        assertNoEconomicMath(app)
        buy.tap()
        XCTAssertTrue(text(app, Self.topUpComplete).waitForExistence(timeout: 8))
        let finish = element(app, "topup.finish")
        XCTAssertTrue(finish.waitForExistence(timeout: 3))
        XCTAssertEqual(finish.label, "Tiếp tục")
        keepScreenshot("U-Store-12-topup-credited-light-vi", of: app)
        finish.tap()
        XCTAssertTrue(element(app, "store.detail.acquire").waitForExistence(timeout: 8),
                      "after a top-up the item can be got")
    }

    /// The Store balance opens the Proton pack sheet: each pack's total and
    /// StoreKit price only (owner ruling 1). Also the App Store Connect IAP
    /// review screenshot (`U-Store-13-pack-sheet-*`).
    @MainActor
    func testStoreBalanceOpensThePackSheet() {
        for (language, locale) in [("vi", "vi_VN"), ("en", "en_US")] {
            let app = launchStore("store.acquire", language: language, locale: locale)
            XCTAssertTrue(element(app, "store.catalog").waitForExistence(timeout: 15))
            // A button only once the coordinator opens checkout.
            let balance = app.buttons.matching(identifier: "store.balance").firstMatch
            XCTAssertTrue(balance.waitForExistence(timeout: 8))
            balance.tap()
            XCTAssertTrue(element(app, "topup.sheet").waitForExistence(timeout: 5))
            XCTAssertTrue(element(app, "topup.buy.com.atum.mobile.protons.100k").waitForExistence(timeout: 5))
            XCTAssertTrue(element(app, "topup.buy.com.atum.mobile.protons.500k").exists)
            XCTAssertTrue(element(app, "topup.restore").exists)
            assertNoEconomicMath(app)
            keepScreenshot("U-Store-13-pack-sheet-medium-light-\(language)", of: app)
            app.swipeUp()
            keepScreenshot("U-Store-13-pack-sheet-large-light-\(language)", of: app)
            app.terminate()
        }
    }

    @MainActor
    func testUncertainOffersOnlyCheckStatusThenRecovers() {
        let app = launchStore("store.uncertain")
        openItem("pet/gigi", in: app)
        let acquire = element(app, "store.detail.acquire")
        XCTAssertTrue(acquire.waitForExistence(timeout: 5))
        acquire.tap()
        element(app, "store.review.confirm").tap()
        XCTAssertTrue(text(app, Self.uncertain).waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "store.review.confirm").exists, "an unanswered write must not offer a new purchase")
        let check = element(app, "store.review.check")
        XCTAssertTrue(check.exists)
        keepScreenshot("U-Store-5-uncertain-light-vi", of: app)

        check.tap()
        XCTAssertTrue(text(app, Self.delivered).waitForExistence(timeout: 5))
        element(app, "store.review.done").tap()
        element(app, "store.purchased.entry").tap()
        let records = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "store.purchased.purchase."))
        XCTAssertTrue(records.firstMatch.waitForExistence(timeout: 3))
        XCTAssertEqual(records.count, 1, "Check status replayed the original key, never a second charge")
    }

    @MainActor
    func testOwnedAssistantChoiceAndRenewalCancellation() {
        let app = launchStore("store.owned")
        XCTAssertTrue(element(app, "store.catalog").waitForExistence(timeout: 15))
        let pet = element(app, "store.item.pet/gigi")
        XCTAssertTrue(pet.waitForExistence(timeout: 5))
        XCTAssertTrue(pet.label.contains(Self.owned))

        pet.tap()
        XCTAssertTrue(text(app, Self.owned).waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "store.detail.acquire").exists)
        keepScreenshot("U-Store-6-owned-light-vi", of: app)
        element(app, "store.sheet.close").tap()

        // A skill is owned per assistant: Mai has it, Lan can still get it.
        openItem("skill/nova", in: app)
        let mai = element(app, "store.assistant.20000000-0000-4000-8000-0000000000a1")
        XCTAssertTrue(mai.waitForExistence(timeout: 5))
        XCTAssertTrue(mai.label.contains(Self.owned))
        XCTAssertTrue(element(app, "store.detail.acquire").waitForExistence(timeout: 3))
        mai.tap()
        XCTAssertTrue(text(app, Self.skillOwned).waitForExistence(timeout: 3))
        XCTAssertFalse(element(app, "store.detail.acquire").exists)
        XCTAssertTrue(element(app, "store.detail.open").exists, "an owned skill opens its assistant's chat")
        keepScreenshot("U-Store-7-skill-owned-light-vi", of: app)
        element(app, "store.sheet.close").tap()

        element(app, "store.purchased.entry").tap()
        XCTAssertTrue(element(app, "store.purchased").waitForExistence(timeout: 3))
        let cancel = element(app, "store.renewal.cancel")
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        keepScreenshot("U-Store-8-purchased-light-vi", of: app)
        cancel.tap()
        // The dialog's Confirm shares its label with other buttons on screen;
        // tap the one the dialog put in front.
        let confirms = app.buttons.matching(NSPredicate(format: "label == %@", "Xác nhận"))
        XCTAssertTrue(confirms.firstMatch.waitForExistence(timeout: 3))
        let confirm = confirms.allElementsBoundByIndex.last(where: \.isHittable)
        XCTAssertNotNil(confirm, "the renewal dialog shows a Confirm")
        confirm?.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", Self.renewalCancelled))
            .firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "store.renewal.cancel").exists)
        keepScreenshot("U-Store-9-renewal-cancelled-light-vi", of: app)
    }

    /// REL-B1 (App Store 1.0): without beta features a hire or skill the
    /// account doesn't own is not listed at all: no row, no "Coming soon",
    /// not found by search, and no empty Assistants "Coming soon" shelf. The
    /// pet is unchanged and still for sale. Light and dark, default and AX5.
    @MainActor
    func testWithoutBetaFeaturesUnownedHiresAndSkillsAreHiddenAndPetsStayForSale() {
        for size in ["UICTContentSizeCategoryL", Self.ax5Size] {
            for dark in [false, true] {
                let suffix = "\(dark ? "dark" : "light")-\(size == Self.ax5Size ? "ax5" : "default")-vi"
                let app = launchStore("store.acquire", contentSize: size,
                                      extra: Self.withoutBeta + ["-atum.appearance", dark ? "dark" : "light"])
                XCTAssertTrue(element(app, "store.catalog").waitForExistence(timeout: 15))
                let pet = element(app, "store.item.pet/gigi")
                let list = app.collectionViews.firstMatch
                for _ in 0..<8 where !(pet.exists && pet.isHittable) { list.swipeUp() }
                XCTAssertTrue(pet.waitForExistence(timeout: 5), "the pet is gone")
                XCTAssertFalse(pet.label.contains(Self.comingSoon), "the pet is Coming soon: \(pet.label)")
                for _ in 0..<8 { list.swipeDown() }
                for id in ["skill/nova", "agent/scout"] {
                    XCTAssertFalse(element(app, "store.item.\(id)").exists, "\(id) is listed without beta features")
                    XCTAssertFalse(element(app, "store.featured.\(id)").exists, "\(id) is featured without beta features")
                }
                XCTAssertFalse(element(app, "store.assistants.soon").exists, "an Assistants Coming soon shelf")
                XCTAssertFalse(app.staticTexts[Self.comingSoon].exists, "Coming soon on Discover")
                keepScreenshot("U-Store-B1-rows-\(suffix)", of: app)

                if size == "UICTContentSizeCategoryL" {
                    openItem("pet/gigi", in: app)
                    let acquire = element(app, "store.detail.acquire")
                    XCTAssertTrue(acquire.waitForExistence(timeout: 8), "a pet can no longer be got")
                    XCTAssertTrue(acquire.isEnabled)
                    XCTAssertFalse(element(app, "store.detail.soon").exists)
                }
                app.terminate()
            }
        }
    }

    /// REL-B1: with beta features the hire and the skill are listed for sale
    /// as before.
    @MainActor
    func testWithBetaFeaturesHiresAndSkillsAreListed() {
        let app = launchStore("store.acquire")
        XCTAssertTrue(element(app, "store.catalog").waitForExistence(timeout: 15))
        let list = app.collectionViews.firstMatch
        for id in ["skill/nova", "agent/scout"] {
            let row = element(app, "store.item.\(id)")
            for _ in 0..<6 where !(row.exists && row.isHittable) { list.swipeUp() }
            XCTAssertTrue(row.waitForExistence(timeout: 5), "\(id) is not listed for a beta account")
            XCTAssertFalse(row.label.contains(Self.comingSoon), "\(id) row: \(row.label)")
        }
    }

    /// r16, desktop #191: an app that cannot open dims only its tile and says
    /// why in place of its subtitle: "Unavailable" ("Chưa bán"). No
    /// coming-soon app row is drawn (owner, 30 Nov 2026). Light and dark.
    @MainActor
    func testDimmedAppRowsSayWhyInPlaceOfTheirSubtitle() {
        for dark in [false, true] {
            let app = launchStore("store.acquire",
                                  extra: ["-AtumScriptedDimmedApps", "-atum.appearance", dark ? "dark" : "light"])
            XCTAssertTrue(element(app, "store.catalog").waitForExistence(timeout: 15))
            let list = app.collectionViews.firstMatch
            for (id, reason) in [("orbit", "Chưa bán")] {
                let row = element(app, "store.app.\(id)")
                for _ in 0..<8 where !(row.exists && row.isHittable) { list.swipeUp() }
                XCTAssertTrue(row.waitForExistence(timeout: 5), id)
                XCTAssertEqual(row.label, "\(id.capitalized), \(reason)", "\(id) row")
                XCTAssertFalse(row.label.contains("subtitle"), "\(id) still shows its subtitle")
                XCTAssertFalse(row.label.contains(Self.comingSoon), "\(id) reads Coming soon")
            }
            keepScreenshot("U-Store-r16-dimmed-apps-\(dark ? "dark" : "light")-vi", of: app)
            app.terminate()
        }
    }

    /// What is already owned is never Coming soon: the owned hire keeps its
    /// row, and the skill Mai owns keeps its row and its sheet. Without beta
    /// features the sheet's picker lists only the assistants that own the
    /// skill (Mai, not Lan), so each owner's chat stays reachable and nothing
    /// new can be got. Default size, then AX5 light and dark.
    @MainActor
    func testWithoutBetaFeaturesOwnedItemsStayUsable() {
        for (size, dark) in [("UICTContentSizeCategoryL", false), (Self.ax5Size, false), (Self.ax5Size, true)] {
            let suffix = "\(dark ? "dark" : "light")-\(size == Self.ax5Size ? "ax5" : "default")-vi"
            let app = launchStore("store.owned", contentSize: size,
                                  extra: Self.withoutBeta + ["-atum.appearance", dark ? "dark" : "light"])
            XCTAssertTrue(element(app, "store.catalog").waitForExistence(timeout: 15))
            if size == "UICTContentSizeCategoryL" {
                let skill = element(app, "store.item.skill/nova")
                XCTAssertTrue(skill.waitForExistence(timeout: 5))
                XCTAssertFalse(skill.label.contains(Self.comingSoon), "an owned skill's row: \(skill.label)")
                let hire = element(app, "store.item.agent/scout")
                XCTAssertTrue(hire.waitForExistence(timeout: 5))
                XCTAssertFalse(hire.label.contains(Self.comingSoon), "an owned hire's row: \(hire.label)")
                XCTAssertTrue(hire.label.contains(Self.owned), "an owned hire's row: \(hire.label)")
                keepScreenshot("U-Store-Z2-owned-rows-light-default-vi", of: app)
            }
            openItem("skill/nova", in: app)
            let open = element(app, "store.detail.open")
            XCTAssertTrue(open.waitForExistence(timeout: 8), "Mai owns the skill, so her chat opens from its sheet")
            XCTAssertTrue(open.isHittable, "Open is clipped")
            let mai = element(app, "store.assistant.\(ScriptedIDs.mai)")
            XCTAssertTrue(mai.exists, "the owner is not listed")
            XCTAssertTrue(mai.isSelected, "the owner is not chosen")
            XCTAssertTrue(mai.label.contains(Self.owned), "the owner row: \(mai.label)")
            XCTAssertFalse(element(app, "store.assistant.\(ScriptedIDs.lanAgent)").exists,
                           "Lan doesn't own the skill and is offered it")
            XCTAssertFalse(element(app, "store.detail.soon").exists)
            XCTAssertFalse(element(app, "store.detail.acquire").exists)
            XCTAssertFalse(element(app, "topup.entry").exists)
            if size == Self.ax5Size {
                let sheet = element(app, "store.sheet")
                for _ in 0..<4 where !mai.isHittable { sheet.swipeUp() }
                XCTAssertTrue(mai.isHittable, "the owner row is out of reach at AX5")
            }
            keepScreenshot("U-Store-Z2-owned-detail-\(suffix)", of: app)
            app.terminate()
        }
    }

    @MainActor
    func testReviewAtAccessibilitySize() {
        let app = launchStore("store.acquire", contentSize: Self.ax5Size)
        openItem("pet/gigi", in: app)
        let acquire = element(app, "store.detail.acquire")
        XCTAssertTrue(acquire.waitForExistence(timeout: 5))
        XCTAssertTrue(acquire.isHittable)
        keepScreenshot("U-Store-10-detail-light-ax5-vi", of: app)
        acquire.tap()
        let confirm = element(app, "store.review.confirm")
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        XCTAssertTrue(confirm.isHittable)
        XCTAssertGreaterThanOrEqual(confirm.frame.height, 44)
        keepScreenshot("U-Store-11-review-light-ax5-vi", of: app)
    }

    /// REL-15 App Store gate: with Apple checkout closed a paid item offers
    /// neither Get nor top-up, only the quiet closed line.
    @MainActor
    func testClosedCheckoutHidesPaidGetAndTopUp() {
        let app = launchStore("store.closed")
        openItem("pet/gigi", in: app)
        XCTAssertTrue(firstAction(app).waitForExistence(timeout: 8))
        keepScreenshot("U-Store-13-paid-checkout-closed-light-vi", of: app)
        let closed = element(app, "store.detail.closed")
        XCTAssertTrue(closed.exists, "the paid item says purchases are not available yet")
        XCTAssertEqual(closed.label, Self.purchasesClosed)
        XCTAssertFalse(element(app, "store.detail.acquire").exists, "no paid Get while checkout is closed")
        XCTAssertFalse(element(app, "topup.entry").exists, "no top-up while checkout is closed")
        assertNoTopUp(app)
        assertNoEconomicMath(app)
    }

    /// The same closed checkout never blocks a free item: Get, review, confirm.
    @MainActor
    func testClosedCheckoutKeepsFreeItemGettable() {
        let app = launchStore("store.closed")
        openItem("pet/mochi", in: app)
        XCTAssertTrue(firstAction(app).waitForExistence(timeout: 8))
        keepScreenshot("U-Store-14-free-checkout-closed-light-vi", of: app)
        let acquire = element(app, "store.detail.acquire")
        XCTAssertTrue(acquire.exists, "a free item can still be got")
        XCTAssertFalse(element(app, "store.detail.closed").exists)
        acquire.tap()
        XCTAssertTrue(element(app, "store.review").waitForExistence(timeout: 3))
        element(app, "store.review.confirm").tap()
        XCTAssertTrue(text(app, Self.delivered).waitForExistence(timeout: 5))
    }

    /// Owner follow-up to REL-15 (13 Nov): with checkout closed the header
    /// keeps the balance but drops its Proton-pack entry; paid prices stay on
    /// the rows and the sheet.
    @MainActor
    func testClosedCheckoutHidesHeaderTopUpButKeepsBalanceAndPrices() {
        let app = launchStore("store.closed")
        XCTAssertTrue(element(app, "store.catalog").waitForExistence(timeout: 15))
        let balance = element(app, "store.balance")
        XCTAssertTrue(balance.waitForExistence(timeout: 8), "the balance stays visible")
        XCTAssertTrue(balance.label.contains("120"), balance.label)
        let row = element(app, "store.item.pet/gigi")
        XCTAssertTrue(row.waitForExistence(timeout: 3))
        XCTAssertTrue(row.label.contains("90"), "the paid price stays on the row: \(row.label)")
        // Give the coordinator time to answer, then check it never offered packs.
        wait(2)
        XCTAssertFalse(app.buttons.matching(identifier: "store.balance").firstMatch.exists,
                       "no Proton-pack entry on the header while checkout is closed")
        keepScreenshot("U-Store-15-header-checkout-closed-\(appearanceTag)-vi", of: app)
        balance.tap()
        wait(1)
        XCTAssertFalse(element(app, "topup.sheet").exists, "the balance opens nothing while closed")
        assertNoTopUp(app)
        assertNoEconomicMath(app)

        openItem("pet/gigi", in: app)
        XCTAssertTrue(element(app, "store.detail.closed").waitForExistence(timeout: 8))
        XCTAssertTrue(visibleTexts(app).contains { $0.contains("90") }, "the paid price stays on the sheet")
        keepScreenshot("U-Store-15-sheet-checkout-closed-\(appearanceTag)-vi", of: app)
    }

    /// Owner follow-up to REL-15 (13 Nov): on a build whose checkout opens,
    /// the sheet waits neutrally while the coordinator settles (no Get, no
    /// "not available" line, no header top-up), then offers Get.
    @MainActor
    func testSettlingCheckoutWaitsNeutrallyThenOffersGet() throws {
        let folder = Self.scratch.appendingPathComponent("checkout-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let release = folder.appendingPathComponent("release")
        let app = launchStore("store.checkout-slow", extra: ["-AtumUITestCheckoutReleaseFile", release.path])
        openItem("pet/gigi", in: app)
        let loading = element(app, "store.detail.loading")
        XCTAssertTrue(loading.waitForExistence(timeout: 20), "a neutral wait while checkout settles")
        XCTAssertFalse(element(app, "store.detail.acquire").exists, "no Get before the coordinator answers")
        XCTAssertFalse(element(app, "store.detail.closed").exists, "no closed line on a build that opens")
        XCTAssertTrue(visibleTexts(app).contains { $0.contains("90") }, "the paid price shows while settling")
        keepScreenshot("U-Store-16-sheet-checkout-settling-\(appearanceTag)-vi", of: app)
        assertNoTopUp(app)
        try Data().write(to: release, options: .atomic)

        let acquire = element(app, "store.detail.acquire")
        let deadline = Date().addingTimeInterval(40)
        var sawClosed = false
        while !acquire.exists, Date() < deadline {
            if element(app, "store.detail.closed").exists { sawClosed = true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        XCTAssertFalse(sawClosed, "the closed line flashed before Get")
        XCTAssertTrue(acquire.exists, "Get once checkout opens")
        XCTAssertFalse(element(app, "store.detail.closed").exists, "no closed line once checkout opens")
        XCTAssertEqual(acquire.label, "Nhận · 90 Proton")
        keepScreenshot("U-Store-16-sheet-checkout-open-\(appearanceTag)-vi", of: app)
        element(app, "store.sheet.close").tap()
        XCTAssertTrue(app.buttons.matching(identifier: "store.balance").firstMatch.waitForExistence(timeout: 5),
                      "the header's Proton-pack entry once checkout is open")
    }

    /// Settling, from launch: the header holds the balance without a
    /// Proton-pack entry until checkout opens.
    @MainActor
    func testSettlingCheckoutKeepsHeaderEntryHiddenUntilOpen() {
        let app = launchStore("store.checkout-slow")
        XCTAssertTrue(element(app, "store.catalog").waitForExistence(timeout: 15))
        XCTAssertTrue(element(app, "store.balance").waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons.matching(identifier: "store.balance").firstMatch.exists,
                       "no Proton-pack entry while checkout settles")
        keepScreenshot("U-Store-16-header-checkout-settling-\(appearanceTag)-vi", of: app)
        XCTAssertTrue(app.buttons.matching(identifier: "store.balance").firstMatch.waitForExistence(timeout: 40),
                      "the entry once checkout opens")
    }

    @MainActor private var appearanceTag: String { XCUIDevice.shared.appearance == .dark ? "dark" : "light" }

    /// The item sheet's settled action: Get or the closed line.
    @MainActor
    private func firstAction(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier IN %@", ["store.detail.acquire", "store.detail.closed"])).firstMatch
    }

    // MARK: Helpers

    @MainActor
    private func launchStore(_ name: String, contentSize: String = "UICTContentSizeCategoryL",
                             language: String = "vi", locale: String = "vi_VN", extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [AtumLaunchArguments.noAnimationsFlag, AtumLaunchArguments.scriptedFlag, name,
                               "-AppleLanguages", "(\(language))", "-AppleLocale", locale,
                               "-UIPreferredContentSizeCategoryName", contentSize] + extra
        app.launch()
        return app
    }

    @MainActor
    private func openItem(_ id: String, in app: XCUIApplication) {
        XCTAssertTrue(element(app, "store.catalog").waitForExistence(timeout: 15))
        let row = element(app, "store.item.\(id)")
        let list = app.collectionViews.firstMatch
        for _ in 0..<6 where !(row.exists && row.isHittable) { list.swipeUp() }
        XCTAssertTrue(row.isHittable, "Store row \(id) is outside the viewport")
        let sheet = element(app, "store.sheet")
        row.tap()
        if !sheet.waitForExistence(timeout: 8), row.isHittable {
            // A tap can settle the list's scroll before opening the row.
            row.tap()
        }
        XCTAssertTrue(sheet.waitForExistence(timeout: 8), "Store row \(id) did not open its sheet")
    }

    /// Owner ruling 1: the pack sheet never shows a paid/bonus split or a rate.
    @MainActor
    private func assertNoEconomicMath(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let value = visibleTexts(app).joined(separator: " ").lowercased()
        for banned in ["bonus", "thưởng", "tặng", "save ", "tiết kiệm", "/ proton", "mỗi proton", "per proton", "vnd"] {
            XCTAssertFalse(value.contains(banned), "pack sheet shows \(banned)", file: file, line: line)
        }
    }

    /// Where Protons are enough, the item itself offers no top-up.
    @MainActor
    private func assertNoTopUp(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let value = visibleTexts(app).joined(separator: " ").lowercased()
        for banned in ["nạp", "top up", "top-up", "mua proton"] {
            XCTAssertFalse(value.contains(banned), "Store shows \(banned)", file: file, line: line)
        }
    }
}
