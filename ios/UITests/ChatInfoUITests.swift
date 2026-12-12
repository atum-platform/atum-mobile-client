import AtumChat
import XCTest

final class ChatInfoUITests: TranscriptUITestCase {
    /// HDR2: the chat transcript (pushed) and its info sheet keep the soft
    /// top scroll edge; the sheet is its own presentation hierarchy.
    @MainActor
    func testTranscriptAndInfoSheetKeepTheSoftTopEdge() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.chatEmpty.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
            + Self.scrollEdgeProbeArguments(probeFolder)
        app.launch()
        let title = app.descendants(matching: .any).matching(identifier: "chat.title").firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 15))
        assertSoftTopEdges("transcript", in: app, probe: probeFolder)
        title.tap()
        XCTAssertTrue(app.textFields.matching(identifier: "assistant.card.name").firstMatch
            .waitForExistence(timeout: 5))
        assertSoftTopEdges("chat-info-sheet", in: app, probe: probeFolder, requiresScrollView: true)
    }

    @MainActor
    func testAssistantInfoOpensTheOneCardWithoutAnEditStep() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.chatEmpty.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()

        let chatTitle = app.descendants(matching: .any).matching(identifier: "chat.title").firstMatch
        XCTAssertTrue(chatTitle.waitForExistence(timeout: 15))
        chatTitle.tap()

        // The info sheet is the card itself: one screen, no "Edit assistant"
        // row. About shows what it helps with as text, with desktop's Edit
        // (the About editor) and the Personality row.
        XCTAssertTrue(app.textFields.matching(identifier: "assistant.card.name").firstMatch
            .waitForExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any)
            .matching(identifier: "assistant.card.about").firstMatch.exists)
        XCTAssertTrue(app.buttons.matching(identifier: "assistant.card.about.edit").firstMatch.exists)
        XCTAssertFalse(app.descendants(matching: .any)
            .matching(identifier: "assistant.card.purpose").firstMatch.exists, "the raw field is only in the editor")
        XCTAssertTrue(app.buttons.matching(identifier: "assistant.card.personality").firstMatch.exists)
        XCTAssertTrue(app.buttons.matching(identifier: "assistant.card.message").firstMatch.exists)
        XCTAssertFalse(app.buttons.matching(identifier: "info.assistant.edit").firstMatch.exists)
    }

    @MainActor
    func testAssistantPurposeSavesWhenLeavingTheField() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.chatEmpty.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()

        let title = app.descendants(matching: .any).matching(identifier: "chat.title").firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 15)); title.tap()
        let edit = app.buttons.matching(identifier: "assistant.card.about.edit").firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 3)); edit.tap()
        let purpose = app.descendants(matching: .any)
            .matching(identifier: "assistant.card.purpose").firstMatch
        XCTAssertTrue(purpose.waitForExistence(timeout: 3))
        purpose.tap()
        purpose.typeText(" Và lịch trình.")
        closeAboutEditor(app)
        XCTAssertTrue(app.descendants(matching: .any)
            .matching(identifier: "assistant.card.saved").firstMatch
            .waitForExistence(timeout: 3))
    }

    @MainActor
    func testAssistantPersonalityOpensTheAboutEditorAndSaves() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.chatEmpty.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()

        let title = app.descendants(matching: .any).matching(identifier: "chat.title").firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 15)); title.tap()
        let personality = app.buttons.matching(identifier: "assistant.card.personality").firstMatch
        XCTAssertTrue(personality.waitForExistence(timeout: 3)); personality.tap()
        let field = app.descendants(matching: .any)
            .matching(identifier: "assistant.card.personality.field").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap(); field.typeText("Điềm tĩnh")
        closeAboutEditor(app)
        XCTAssertTrue(app.descendants(matching: .any)
            .matching(identifier: "assistant.card.saved").firstMatch
            .waitForExistence(timeout: 3))
    }

    // MARK: Desktop PR #95: field merge, conflict line, length hint

    @MainActor
    private func openPersonaCard(language: String, locale: String, size: String, dark: Bool,
                                 extra: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.chatEmpty.rawValue)
            + ["-AppleLanguages", "(\(language))", "-AppleLocale", locale,
               "-UIPreferredContentSizeCategoryName", size,
               "-atum.appearance", dark ? "dark" : "light"]
            + probeArguments + extra
        app.launch()
        let title = element(app, "chat.title")
        XCTAssertTrue(title.waitForExistence(timeout: 15)); title.tap()
        return app
    }

    /// Scroll the card's list up by dragging its own side margin. The card is
    /// a system list (UX polish P2) whose persona fields scroll their own long
    /// text; a swipe from the screen's centre can start on such a field and
    /// scroll only its text, never the list (AX5, a long persona). The margin
    /// beside the groups belongs to the list alone.
    ///
    /// Going back the drag is short. Once the list reaches its top, the rest of
    /// a drag pulls the sheet itself down, and a long one (0.4 of the list,
    /// about 320 pt on a 390 x 844 phone) leaves it at its medium detent: the
    /// rows under the header are then off screen and the next drags start
    /// above the sheet, until one closes it (hosted iPhone 16e, PR #110, 26
    /// Nov). A short overshoot settles back at the large detent.
    @MainActor
    private func scrollCardList(_ app: XCUIApplication, back: Bool = false) {
        let list = panelList(app)
        guard list.exists else { if back { app.swipeDown() } else { app.swipeUp() }; return }
        let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: back ? 0.2 : 0.6))
            .withOffset(CGVector(dx: 6, dy: 0))
        let travel = list.frame.height * (back ? 0.18 : -0.4)
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: travel)),
                    withVelocity: .slow, thenHoldForDuration: 0.1)
    }

    /// The About editor's Done (desktop `data-assistant-card-about-done`):
    /// leaving the field and closing both save what was typed.
    @MainActor
    func closeAboutEditor(_ app: XCUIApplication) {
        let done = app.buttons.matching(identifier: "assistant.card.about.done").firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 3), "the About editor has no Done")
        done.tap()
        XCTAssertTrue(waitFor(3) { !done.exists }, "the About editor did not close")
    }

    /// Another device changed "What you do" while it was being edited: the
    /// card writes nothing over it, shows desktop's conflict line (no Retry)
    /// and the latest text.
    @MainActor
    func testAPurposeChangedElsewhereShowsTheLatestAndDesktopsLine() {
        let app = openPersonaCard(language: "en", locale: "en_US", size: "UICTContentSizeCategoryL",
                                  dark: false, extra: ["-AtumScriptedPersonaElsewhere"])
        let edit = app.buttons.matching(identifier: "assistant.card.about.edit").firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 5)); edit.tap()
        let purpose = element(app, "assistant.card.purpose")
        XCTAssertTrue(purpose.waitForExistence(timeout: 5))
        purpose.tap()
        purpose.typeText(" And email.")
        closeAboutEditor(app)
        let band = element(app, "assistant.card.persona-conflict")
        XCTAssertTrue(band.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["This field changed while you were editing. Showing the latest version."]
            .exists)
        XCTAssertFalse(app.buttons["Try again"].exists)
        XCTAssertFalse(element(app, "assistant.card.saved").exists)
        // The card's About reads the other device's latest text.
        XCTAssertEqual(element(app, "assistant.card.about").label, "Writes the weekly report.")
        XCTAssertTrue(probeLines("persona-save.txt").isEmpty, "the stale purpose was written")
        keepScreenshot("w4-e4-persona-conflict-light", of: app)
    }

    /// A personality edit that meets the same newer definition is rebased on
    /// it: the other device's purpose stays, the personality saves, and the
    /// quiet length hint reads under the main field in the About editor
    /// (dark, AX5).
    @MainActor
    func testAPersonalityEditKeepsTheOtherDevicesPurposeInDarkAtAX5() {
        let app = openPersonaCard(language: "vi", locale: "vi_VN",
                                  size: "UICTContentSizeCategoryAccessibilityXXXL", dark: true,
                                  extra: ["-AtumScriptedPersonaElsewhere", "-AtumScriptedPersonaLong"])
        let personality = app.buttons.matching(identifier: "assistant.card.personality").firstMatch
        let screen = app.windows.firstMatch.frame
        // Whole on screen, not just hittable: at AX5 the row first shows cut
        // off at the screen's foot, and a tap at its middle lands below the
        // screen (r19 hosted shard 1, after W4-UI-B's longer About section).
        func openPersonality() -> Bool {
            func rowIsReachable() -> Bool {
                personality.exists && personality.isHittable && personality.frame.maxY <= screen.maxY - 40
            }
            for _ in 0..<10 where !rowIsReachable() { scrollCardList(app) }
            guard rowIsReachable() else {
                XCTFail("the Personality row did not scroll into view: \(boundedHierarchy(app))")
                return false
            }
            personality.tap()
            return true
        }
        guard openPersonality() else { return }
        // The row opens the About editor on the personality, which takes
        // focus by itself; tap only if it has not yet.
        let field = element(app, "assistant.card.personality.field")
        XCTAssertTrue(field.waitForExistence(timeout: 3),
                      "no About editor after the Personality tap: \(boundedHierarchy(app))")
        _ = app.keyboards.firstMatch.waitForExistence(timeout: 3)
        for _ in 0..<3 where !app.keyboards.firstMatch.exists {
            field.tap()
            _ = app.keyboards.firstMatch.waitForExistence(timeout: 3)
        }
        XCTAssertTrue(app.keyboards.firstMatch.exists, "the personality field never took focus")
        field.typeText(" Vui vẻ.")
        closeAboutEditor(app)
        // "Saved" (in the header) and the conflict band (the group under it,
        // above the handle row) head the card. The list builds rows only once
        // they are on screen, so scroll back until the header and the handle
        // row are both built: the band between them would then be built too.
        let saved = element(app, "assistant.card.saved")
        let handle = element(app, "assistant.card.handle")
        // Back-drags are short (see scrollCardList), so allow more of them.
        for _ in 0..<16 where !(saved.exists && saved.isHittable && handle.exists) {
            scrollCardList(app, back: true)
        }
        XCTAssertTrue(saved.waitForExistence(timeout: 5),
                      "Saved is not in the card header; card list at \(panelList(app).frame)")
        XCTAssertTrue(handle.exists, "the handle row under the band is not on screen")
        XCTAssertFalse(element(app, "assistant.card.persona-conflict").exists)
        let saves = probeLines("persona-save.txt").map(\.text)
        XCTAssertEqual(saves.count, 1)
        // Where the caret lands on tap varies, so read the section, not its order.
        let who = saves.first?.components(separatedBy: "## Who you are||").last?
            .components(separatedBy: "||## What you do").first ?? ""
        XCTAssertTrue(who.contains("Calm.") && who.contains("Vui vẻ."), "\(who)")
        XCTAssertTrue(saves.first?.contains("Writes the weekly report.") == true, "the other field was reverted")
        XCTAssertFalse(saves.first?.contains("Plans and writes.") == true, "the other field was reverted")
        // Edit opens the About editor on the purpose field at AX5.
        let edit = app.buttons.matching(identifier: "assistant.card.about.edit").firstMatch
        for _ in 0..<8 where !(edit.exists && edit.isHittable) { scrollCardList(app, back: true) }
        XCTAssertTrue(edit.waitForExistence(timeout: 3)); edit.tap()
        let editorDone = app.buttons.matching(identifier: "assistant.card.about.done").firstMatch
        guard editorDone.waitForExistence(timeout: 5) else {
            XCTFail("the About editor did not open on Edit at AX5: \(boundedHierarchy(app))")
            return
        }
        let purpose = element(app, "assistant.card.purpose")
        guard purpose.waitForExistence(timeout: 5) else {
            XCTFail("Edit did not open on the purpose field: \(boundedHierarchy(app))")
            return
        }
        closeAboutEditor(app)

        // Personality opens the same editor at the section immediately after
        // the hint. Focusing the long purpose can fill the AX5 viewport even
        // as the form scrolls, so approach its footer from Personality.
        guard openPersonality() else { return }
        guard field.waitForExistence(timeout: 5) else {
            XCTFail("the About editor did not reopen on Personality: \(boundedHierarchy(app))")
            return
        }
        let keyboard = app.keyboards.firstMatch
        _ = keyboard.waitForExistence(timeout: 5)
        let hintCopy = "Trợ lý có thể chỉ đọc một phần hướng dẫn này."
        let hint = app.staticTexts.matching(NSPredicate(
            format: "identifier == %@ OR label == %@", "assistant.card.long-persona", hintCopy
        )).firstMatch
        func visibleEditorFrame() -> CGRect {
            let top = editorDone.frame.maxY
            // XCTest reports the frame of the keys. The keyboard's glass
            // extends above it and can intercept a drag in that band.
            let bottom = keyboard.exists ? keyboard.frame.minY - 48 : screen.maxY - 34
            return CGRect(x: screen.minX, y: top, width: screen.width, height: bottom - top)
        }
        func hintIsVisible(in frame: CGRect) -> Bool {
            hint.exists && hint.isHittable && !hint.frame.isEmpty && frame.contains(hint.frame)
        }

        // The keyboard can slide the first line behind the navigation bar.
        // A short downward drag in the gutter brings that line back.
        let gutterX = field.frame.minX - screen.minX - 8
        for _ in 0..<4 {
            let visible = visibleEditorFrame()
            if hintIsVisible(in: visible) { break }
            let start = app.coordinate(withNormalizedOffset: .zero).withOffset(
                CGVector(dx: gutterX, dy: visible.midY - screen.minY)
            )
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 64)),
                        withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        XCTAssertTrue(hintIsVisible(in: visibleEditorFrame()),
                      "the length hint is not reachable at AX5: viewport \(visibleEditorFrame()), "
                      + "hint \(hint.exists ? hint.frame.debugDescription : "absent")")
        XCTAssertEqual(hint.label, hintCopy)
        keepScreenshot("w4-e4-persona-long-dark-ax5", of: app)
        closeAboutEditor(app)
        XCTAssertEqual(probeLines("persona-save.txt").count, 1, "opening and closing the editor wrote")
    }

    @MainActor
    func testAssistantRoutineCreatesAndShowsAuthenticatedRunHistory() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.chatEmpty.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()

        let title = app.descendants(matching: .any).matching(identifier: "chat.title").firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 15))
        title.tap()
        let routines = app.buttons.matching(identifier: "assistant.card.routines").firstMatch
        if !routines.waitForExistence(timeout: 2) { app.swipeUp() }
        XCTAssertTrue(routines.waitForExistence(timeout: 3)); routines.tap()

        let add = app.buttons.matching(identifier: "assistant.routines.add").firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 3)); add.tap()
        let routineTitle = app.textFields.matching(identifier: "assistant.routine.title").firstMatch
        let instruction = app.textFields.matching(identifier: "assistant.routine.instruction").firstMatch
        XCTAssertTrue(routineTitle.waitForExistence(timeout: 3)); routineTitle.tap(); routineTitle.typeText("Lên kế hoạch ngày")
        instruction.tap(); instruction.typeText("Tóm tắt lịch và ba ưu tiên.")
        let save = app.buttons.matching(identifier: "assistant.routine.save").firstMatch
        XCTAssertTrue(save.isEnabled); save.tap()
        XCTAssertTrue(app.staticTexts["Lên kế hoạch ngày"].waitForExistence(timeout: 3))

        app.staticTexts["Morning brief"].tap()
        let run = app.buttons.matching(identifier: "assistant.routine.run").firstMatch
        // The routine page pushes in; let it settle before scrolling for Run.
        for _ in 0..<5 where !run.waitForExistence(timeout: 1.5) {
            app.swipeUp()
        }
        XCTAssertTrue(run.waitForExistence(timeout: 3)); run.tap()
        let history = app.buttons.matching(identifier: "assistant.routine.history").firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 3)); history.tap()
        XCTAssertTrue(app.staticTexts["Đã xong"].waitForExistence(timeout: 3))
    }

    @MainActor
    func testAssistantCardModelRowOpensTheComposerPicker() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.chatEmpty.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
            + probeArguments
        app.launch()

        let title = app.descendants(matching: .any).matching(identifier: "chat.title").firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 15))
        title.tap()
        let model = app.buttons.matching(identifier: "assistant.card.model").firstMatch
        if !model.waitForExistence(timeout: 8) { app.swipeUp() }
        XCTAssertTrue(model.waitForExistence(timeout: 10))
        model.tap()
        let hard = app.buttons.matching(identifier: "phone.model.row.nhat-thuc").firstMatch
        // The sheet can take over 3 s to present on a hosted runner (#44 shard 2,
        // `86228cb`, 12 Nov); every first-row wait after opening it is 10 s.
        XCTAssertTrue(hard.waitForExistence(timeout: 10))
        let confirm = app.buttons["phone.model.confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertEqual(confirm.label, "Xong")

        hard.tap()
        XCTAssertTrue(waitFor(3) { hard.isSelected })
        XCTAssertNotEqual(hard.value as? String, "Đang dùng", "staged is not saved")
        XCTAssertEqual(confirm.label, "Lưu")
        XCTAssertTrue(probeLines("model-choice.txt").isEmpty, "staging must not write a model")
        confirm.tap()
        XCTAssertTrue(hard.waitForNonExistence(timeout: 10), "Save closes the picker")
        // A hosted runner can take seconds to land the write (#46 shard 2, `9d63d30`, 12 Nov).
        XCTAssertTrue(waitFor(10) { model.exists && model.label.contains("GPT-6.1 Terra") },
                      "card: \(model.label)")
    }

    /// Retains the workflow selector from the pre-Kit destination picker.
    /// The approved one-card design has one server-backed Atum choice with no
    /// route step; choosing another eligible Atum model still saves in place.
    @MainActor
    func testAssistantCardChoosesOneServerDestinationDefault() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.chatEmpty.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
            + probeArguments
        app.launch()

        let title = app.descendants(matching: .any).matching(identifier: "chat.title").firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 15)); title.tap()
        let model = app.buttons.matching(identifier: "assistant.card.model").firstMatch
        if !model.waitForExistence(timeout: 8) { app.swipeUp() }
        XCTAssertTrue(model.waitForExistence(timeout: 10)); model.tap()

        let current = app.buttons.matching(identifier: "phone.model.row.nguyet-thuc").firstMatch
        XCTAssertTrue(current.waitForExistence(timeout: 10))
        XCTAssertTrue(current.isSelected)
        XCTAssertEqual(current.value as? String, "Đang dùng")
        let hard = app.buttons.matching(identifier: "phone.model.row.nhat-thuc").firstMatch
        XCTAssertTrue(hard.exists)
        XCTAssertFalse(hard.isSelected)
        hard.tap()
        let confirm = app.buttons["phone.model.confirm"]
        XCTAssertTrue(waitFor(3) { confirm.label == "Lưu" })
        confirm.tap()
        XCTAssertTrue(hard.waitForNonExistence(timeout: 10), "Save closes the picker")
        XCTAssertEqual(probeLines("model-choice.txt").map(\.text), ["saved nhat-thuc 2 medium"])
        XCTAssertTrue(waitFor(10) { model.exists && model.label.contains("GPT-6.1 Terra") },
                      "card: \(model.label)")

        model.tap()
        XCTAssertTrue(hard.waitForExistence(timeout: 10))
        XCTAssertTrue(hard.isSelected)
        XCTAssertEqual(hard.value as? String, "Đang dùng")
        XCTAssertFalse(current.isSelected)
    }

    /// Retains the second workflow selector while asserting the approved Kit
    /// replacement: the one-card conversation picker exposes no external-Mac
    /// destination, and favorites remain scoped to rows actually in this menu.
    @MainActor
    func testAssistantCardPickerKeepsExternalMacTruthfulReadOnlyAndFavoritesScoped() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.chatEmpty.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()

        let title = app.descendants(matching: .any).matching(identifier: "chat.title").firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 15)); title.tap()
        let model = app.buttons.matching(identifier: "assistant.card.model").firstMatch
        if !model.waitForExistence(timeout: 8) { app.swipeUp() }
        XCTAssertTrue(model.waitForExistence(timeout: 10)); model.tap()

        XCTAssertTrue(app.buttons.matching(identifier: "phone.model.row.nguyet-thuc").firstMatch
            .waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "assistant.model.destination.")).firstMatch.exists)
        XCTAssertTrue(app.buttons.matching(identifier: "phone.model.favorite.nguyet-thuc").firstMatch.exists)
        XCTAssertFalse(app.buttons.matching(identifier: "phone.model.favorite.openai/gpt-6.1-sol").firstMatch.exists)
        XCTAssertFalse(app.buttons.matching(identifier: "phone.model.row.openai/gpt-6.1-sol").firstMatch.exists)
        XCTAssertTrue(app.buttons.matching(identifier: "phone.model.filter").firstMatch.exists)
    }

    @MainActor
    func testAssistantComposerModelChoiceSavesAnEligibleServerOption() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.chatEmpty.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
            + probeArguments
        app.launch()

        let model = app.buttons.matching(identifier: "composer.model").firstMatch
        XCTAssertTrue(model.waitForExistence(timeout: 15))
        // The plain model name from the offer, once every read has settled
        // (owner, 2026-11-29: no moniker, no default while reads are in flight).
        XCTAssertTrue(waitFor(10) { model.label == "GPT-6 Luna" }, model.label)
        model.tap()
        let hard = app.buttons.matching(identifier: "phone.model.row.nhat-thuc").firstMatch
        XCTAssertTrue(hard.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["GPT-6.1 Terra"].exists, "each Atum model is named by its plain name")
        XCTAssertTrue(app.staticTexts["Phù hợp tác vụ hàng ngày"].exists,
                      "the default model names what it is for")
        XCTAssertTrue(app.staticTexts["Phù hợp với tác vụ khó khăn"].exists,
                      "the hard model names what it is for")
        XCTAssertFalse(app.staticTexts["~20× Proton"].exists)
        // T3: a tap stages the model; Save writes it and closes the sheet.
        hard.tap()
        XCTAssertNotEqual(probeLines("model-choice.txt").last?.text, "saved nhat-thuc 2 medium",
                          "staging a model wrote it")
        app.buttons.matching(identifier: "phone.model.confirm").firstMatch.tap()
        XCTAssertTrue(waitFor(3) {
            probeLines("model-choice.txt").last?.text == "saved nhat-thuc 2 medium"
        }, "Save did not reach the scripted save boundary\n\(boundedHierarchy(app))")
        // The probe line lands when the scripted save returns; the sheet closes a
        // beat later, and a slow CI simulator needs more than one 3 s predicate poll.
        XCTAssertTrue(waitFor(10) { !hard.exists && model.label == "GPT-6.1 Terra" }, boundedHierarchy(app))
    }

    /// T3 stages a model's options with it: Reasoning shows the staged model's
    /// levels, and Save writes the model at the level chosen for it.
    @MainActor
    func testAssistantComposerSavesAStagedModelAtItsStagedReasoningLevel() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.chatEmpty.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
            + probeArguments
        app.launch()

        let model = app.buttons.matching(identifier: "composer.model").firstMatch
        XCTAssertTrue(waitFor(15) { model.exists && model.label == "GPT-6 Luna" }, model.label)
        model.tap()
        let hard = app.buttons.matching(identifier: "phone.model.row.nhat-thuc").firstMatch
        XCTAssertTrue(hard.waitForExistence(timeout: 10))
        hard.tap()
        let reasoning = app.buttons.matching(identifier: "phone.model.reasoning").firstMatch
        XCTAssertTrue(reasoning.waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertTrue(reasoning.label.contains("Medium"), reasoning.label)
        reasoning.tap()
        let high = app.buttons.matching(identifier: "phone.model.reasoning.high").firstMatch
        XCTAssertTrue(high.waitForExistence(timeout: 5), boundedHierarchy(app))
        // The row reads the level's word, then its cost note when it has one.
        XCTAssertTrue(Self.isLevelLabel(high.label, word: "High"),
                      "T3's word, in English in every locale: \(high.label)")
        high.tap()
        XCTAssertTrue(waitFor(5) { reasoning.exists && reasoning.label.contains("High") }, boundedHierarchy(app))
        XCTAssertFalse(probeLines("model-choice.txt").contains { $0.text.hasPrefix("saved nhat-thuc") },
                       "a staged level wrote before Save")
        app.buttons.matching(identifier: "phone.model.confirm").firstMatch.tap()
        XCTAssertTrue(waitFor(5) {
            probeLines("model-choice.txt").last?.text == "saved nhat-thuc 2 high"
        }, "Save did not write the staged level\n\(boundedHierarchy(app))")
    }

    @MainActor
    func testAssistantComposerReasoningLevelSavesTheCurrentModelWithTheChosenLevel() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.chatEmpty.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
            + probeArguments
        app.launch()

        let model = app.buttons.matching(identifier: "composer.model").firstMatch
        XCTAssertTrue(model.waitForExistence(timeout: 15))
        model.tap()
        // T3's Options card: Reasoning with the saved level, opening its levels.
        let reasoning = app.buttons.matching(identifier: "phone.model.reasoning").firstMatch
        XCTAssertTrue(reasoning.waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertTrue(reasoning.label.contains("Medium"), reasoning.label)
        reasoning.tap()
        let medium = app.buttons.matching(identifier: "phone.model.reasoning.medium").firstMatch
        XCTAssertTrue(medium.waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertTrue(medium.isSelected)
        for (id, word) in [("low", "Low"), ("medium", "Medium"), ("high", "High")] {
            let label = app.buttons.matching(identifier: "phone.model.reasoning." + id).firstMatch.label
            XCTAssertTrue(Self.isLevelLabel(label, word: word), label)
        }
        XCTAssertFalse(app.staticTexts["Cân bằng"].exists, "no invented level names")
        app.buttons.matching(identifier: "phone.model.reasoning.high").firstMatch.tap()
        XCTAssertTrue(waitFor(3) {
            probeLines("model-choice.txt").last?.text == "saved nguyet-thuc 2 high"
        }, "The reasoning level did not reach the scripted save boundary\n\(boundedHierarchy(app))")
        XCTAssertTrue(waitFor(5) { reasoning.exists && reasoning.label.contains("High") }, boundedHierarchy(app))
        // It is the same model: the check did not move.
        let current = app.buttons.matching(identifier: "phone.model.row.nguyet-thuc").firstMatch
        XCTAssertEqual(current.value as? String, "Đang dùng")
    }

    /// A reasoning row's label: the level's word alone, or the word and then the
    /// row's note (High and above carry the cost note), as XCUITest joins a
    /// button's texts with ", ".
    private static func isLevelLabel(_ label: String, word: String) -> Bool {
        label == word || label.hasPrefix(word + ", ")
    }

    /// A personal group's panel (M2): name, topic and "N members"
    /// (Members is its own page), the assistant-access line, Pin as a switch
    /// that answers at once, and Notifications as the four-choice menu (S3).
    @MainActor
    func testGroupInfoShowsMembersRowAndOptimisticSwitches() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.chatKinds.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()

        let title = app.descendants(matching: .any).matching(identifier: "chat.title").firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 15), "Chat title button did not appear")
        title.tap()

        let sheet = app.descendants(matching: .any).matching(identifier: "info.sheet").firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 3), "Info sheet did not appear")
        XCTAssertTrue(app.staticTexts["Nhóm thử"].exists)
        XCTAssertTrue(app.staticTexts["4 thành viên"].exists)
        let scroll = panelList(app)
        XCTAssertTrue(scroll.waitForExistence(timeout: 10))
        // Give the medium sheet enough travel to expand. The drag starts
        // inside its scroll view and can end above the medium detent.
        let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        let assistantAccess = scroll.descendants(matching: .any)
            .matching(identifier: "info.assistant-access").firstMatch
        // The list builds a row once it is scrolled to.
        XCTAssertTrue(revealByScrolling(assistantAccess, in: scroll), boundedHierarchy(app))
        XCTAssertTrue(assistantAccess.label.contains("Trợ lý của bạn có thể đọc"))
        XCTAssertTrue(assistantAccess.label.contains("tin nhắn của người khác trong nhóm"))
        XCTAssertTrue(assistantAccess.label.localizedCaseInsensitiveContains("nhà cung cấp mô hình"))
        XCTAssertTrue(assistantAccess.label.contains("ngừng đọc tin nhắn mới"))
        XCTAssertTrue(assistantAccess.label.contains("không hoàn tác"))

        for id in ["info.pin"] {
            let toggle = scroll.switches.matching(identifier: id).firstMatch
            XCTAssertTrue(toggle.waitForExistence(timeout: 10), "missing \(id)")
            let knob = toggle.switches.firstMatch
            let hasKnob = knob.exists
            let target = hasKnob ? knob : toggle
            // XCTest can report a switch at the home indicator as hittable.
            // Scroll it inside the sheet before sending the coordinate tap.
            guard revealByScrolling(target, in: scroll, up: nil, verticalInset: 44) else {
                XCTFail("\(id) did not scroll into the sheet's safe tap area: \(scroll.debugDescription.prefix(4_000))")
                return
            }
            XCTAssertTrue(waitFor(15) { target.exists && target.isHittable && toggle.value as? String == "0" },
                          "\(id) did not become tappable and off: \(boundedHierarchy(app))")
            let horizontalOffset: CGFloat = hasKnob ? 0.5 : 0.9
            target.coordinate(withNormalizedOffset: CGVector(dx: horizontalOffset, dy: 0.5)).tap()

            XCTAssertTrue(waitFor(15) { toggle.exists && toggle.value as? String == "1" },
                          "\(id) did not turn on: \(boundedHierarchy(app))")
        }

        // S3: the scripted room inherits All. Choosing Mentions & keywords
        // keeps the confirmed value until the scripted sync lands.
        let notifications = scroll.descendants(matching: .any)
            .matching(identifier: "info.notifications").firstMatch
        XCTAssertTrue(revealByScrolling(notifications, in: scroll, up: nil, verticalInset: 44),
                      boundedHierarchy(app))
        XCTAssertTrue(waitFor(10) { notifications.isEnabled && notifications.value as? String == "Tất cả" },
                      "notifications did not read inherited All: \(boundedHierarchy(app))")
        notifications.tap()
        let mentions = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Nhắc đến và từ khóa"))
            .firstMatch
        XCTAssertTrue(mentions.waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Khôi phục mặc định"))
            .firstMatch.exists, "Restore default is missing from the menu")
        mentions.tap()
        XCTAssertTrue(waitFor(15) { notifications.value as? String == "Nhắc đến và từ khóa" },
                      "notifications did not change: \(boundedHierarchy(app))")

        keepScreenshot("s2-chat-info-group-light-vi", of: app)
    }

    @MainActor
    func testAppInfoConfirmsPhoneOnlyChatDeletion() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.botMoonNotice.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()

        let title = app.descendants(matching: .any).matching(identifier: "chat.title").firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 15))
        title.tap()
        let delete = app.descendants(matching: .any).matching(identifier: "info.delete").firstMatch
        // Below the fold at medium; the list builds the row once it is scrolled to.
        XCTAssertTrue(panelList(app).waitForExistence(timeout: 3), boundedHierarchy(app))
        XCTAssertTrue(revealByScrolling(delete, in: panelList(app)), boundedHierarchy(app))
        delete.tap()

        XCTAssertTrue(app.staticTexts["Xóa cuộc trò chuyện này?"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(
            format: "label CONTAINS %@", "Tin nhắn với Moon vẫn được giữ lại"
        )).firstMatch.exists)
        app.sheets.buttons["Xóa cuộc trò chuyện"].tap()
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "info.sheet").firstMatch
            .waitForExistence(timeout: 1))
    }

    @MainActor
    func testInfoPinIsDisabledAtFiveRoomLimit() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.botMoonNotice.rawValue)
            + [AtumLaunchArguments.scriptedPinsFullFlag,
               "-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()

        let title = app.descendants(matching: .any).matching(identifier: "chat.title").firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 15))
        title.tap()
        let pin = app.descendants(matching: .any).matching(identifier: "info.pin").firstMatch
        XCTAssertTrue(pin.waitForExistence(timeout: 3))
        XCTAssertFalse(pin.isEnabled)
        XCTAssertTrue(app.staticTexts["Chỉ ghim tối đa 5 cuộc trò chuyện"].exists)
    }
}
