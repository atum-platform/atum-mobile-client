import AtumChat
import XCTest

/// W4-AK2: the place icon beside the assistant's name in the chat title, the
/// Home row and the card, and the companion roaming along the composer
/// (desktop #190: `agent-place-icon.tsx:127`, `pet/agent-pet.tsx:122`). In
/// Vietnamese, from the pinned `agent-place-copy` words. Scripted only:
/// `-AtumScriptedAgentPlace` and `-AtumScriptedAgentPet` stand in for the
/// account's reads.
final class AgentPlacePetUITests: TranscriptUITestCase {
    private static let placeFlag = "-AtumScriptedAgentPlace"
    private static let petFlag = "-AtumScriptedAgentPet"

    /// What the title, the row and the card say for each scripted place.
    private let placeWords: [String: String] = [
        "cloud": "Đang làm việc trên đám mây",
        "mac": "Đang làm việc trên MacBook Air",
        "mac-unnamed": "Đang làm việc trên một máy Mac",
        "mac-off": "Làm việc trên Mac Studio, máy đang tắt",
        "macs": "Đang làm việc trên các máy Mac của bạn",
        "macs-off": "Làm việc trên các máy Mac của bạn, các máy đang tắt",
    ]

    @MainActor
    func testChatTitleNamesEachPlaceAndNothingWhileTheReadIsPending() throws {
        for (state, words) in placeWords.sorted(by: { $0.key < $1.key }) {
            let app = launchChat(ScriptedScenario.chatBubbles.rawValue, extra: [Self.placeFlag, state])
            let title = element(app, "chat.title")
            XCTAssertTrue(title.waitForExistence(timeout: 15), boundedHierarchy(app))
            XCTAssertTrue(waitFor(3) { (title.value as? String)?.contains(words) == true },
                          "\(state): \(String(describing: title.value))")
            if state == "mac-off" || state == "cloud" { keepScreenshot("w4-ak2-title-\(state)", of: app) }
            app.terminate()
        }
        let folder = Self.liveEvidence.appendingPathComponent("probe/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let app = launchChat(ScriptedScenario.chatBubbles.rawValue,
                             extra: [Self.placeFlag, "pending", "-AtumUITestProbeDir", folder.path])
        let title = element(app, "chat.title")
        XCTAssertTrue(title.waitForExistence(timeout: 15))
        let value = title.value as? String ?? ""
        for words in placeWords.values {
            XCTAssertFalse(value.contains(words), "a pending read named a place: \(value)")
        }
        try Data().write(to: folder.appendingPathComponent("release-agent-place"), options: .atomic)
        let cloud = try XCTUnwrap(placeWords["cloud"])
        XCTAssertTrue(waitFor(5) { (title.value as? String)?.contains(cloud) == true }, boundedHierarchy(app))
    }

    @MainActor
    func testCardShowsThePlaceBesideTheName() throws {
        let app = launchChat(ScriptedScenario.chatEmpty.rawValue, extra: [Self.placeFlag, "mac-off"])
        let title = element(app, "chat.title")
        XCTAssertTrue(title.waitForExistence(timeout: 15))
        title.tap()
        let name = app.textFields.matching(identifier: "assistant.card.name").firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 3), boundedHierarchy(app))
        let place = element(app, "assistant.card.place")
        XCTAssertTrue(place.waitForExistence(timeout: 3), boundedHierarchy(app))
        XCTAssertEqual(place.label, placeWords["mac-off"])
        XCTAssertLessThan(abs(place.frame.midY - name.frame.midY), 16, "the icon is not beside the name")
        keepScreenshot("w4-ak2-card-mac-off", of: app)
    }

    @MainActor
    func testHomeAssistantRowReadsItsPlace() throws {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL", Self.placeFlag, "macs"]
        app.launch()
        let atum = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Atum'")).firstMatch
        XCTAssertTrue(atum.waitForExistence(timeout: 15), boundedHierarchy(app))
        let words = try XCTUnwrap(placeWords["macs"])
        XCTAssertTrue(atum.label.hasPrefix("Atum, \(words)"), atum.label)
        keepScreenshot("w4-ak2-home-macs", of: app)
    }

    @MainActor
    func testCompanionStandsOnTheComposerOnlyWhenResolved() throws {
        let app = launchChat(ScriptedScenario.chatBubbles.rawValue, extra: [Self.petFlag, "gigi"])
        let pet = element(app, "chat.pet")
        XCTAssertTrue(pet.waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertEqual(pet.label, "Thú cưng")
        XCTAssertEqual(pet.value as? String, "Gigi")
        let composer = composerField(app)
        XCTAssertTrue(composer.waitForExistence(timeout: 5), boundedHierarchy(app))
        let send = app.buttons[AccessibilityID.composerSend]
        XCTAssertTrue(send.exists)
        keepScreenshot("w4-ak2-pet-gigi", of: app)

        let petFrame = pet.frame
        let column = transcript(app).frame
        XCTAssertFalse(petFrame.isEmpty)
        XCTAssertGreaterThanOrEqual(petFrame.minX, column.minX - Self.framePoints)
        XCTAssertLessThanOrEqual(petFrame.maxX, column.maxX + Self.framePoints)
        XCTAssertFalse(petFrame.intersects(send.frame), "Gigi's sprite reaches the Send button")

        // The sprite cell includes transparent padding below her feet. Tap
        // the field where that cell overlaps it and confirm the field gets focus.
        let composerFrame = composer.frame
        let overlap = petFrame.intersection(composerFrame)
        if overlap.isEmpty {
            composer.tap()
        } else {
            composer.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: overlap.midX - composerFrame.minX, dy: overlap.midY - composerFrame.minY))
                .tap()
        }
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "Gigi blocked the composer field")
        app.terminate()

        for state in ["none", "off", "unavailable", "personal"] {
            let app = launchChat(ScriptedScenario.chatBubbles.rawValue, extra: [Self.petFlag, state])
            XCTAssertTrue(element(app, "chat.title").waitForExistence(timeout: 15))
            XCTAssertFalse(element(app, "chat.pet").waitForExistence(timeout: 2), "\(state) drew a companion")
            app.terminate()
        }
    }

    /// R17: a tap opens desktop's actions (`pet/actions.ts:112`); Hide saves
    /// the account's binding off and she leaves at once; the card's Show
    /// companion (desktop `popover.tsx:177`) brings her back.
    @MainActor
    func testCompanionHidesFromHerActionsAndShowsAgainFromTheCard() throws {
        let app = launchChat(ScriptedScenario.chatBubbles.rawValue, extra: [Self.petFlag, "gigi"])
        let pet = element(app, "chat.pet")
        XCTAssertTrue(pet.waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertTrue(pet.isHittable, "she takes a tap")
        pet.tap()
        let actions = element(app, "chat.pet.actions")
        XCTAssertTrue(actions.waitForExistence(timeout: 3), boundedHierarchy(app))
        for (id, words) in [("chat.pet.wave", "Vẫy tay"), ("chat.pet.sit", "Ngồi"), ("chat.pet.lounge", "Nằm nghỉ"),
                            ("chat.pet.change", "Đổi thú cưng")] {
            XCTAssertEqual(app.buttons[id].label, words)
        }
        let hide = app.buttons["chat.pet.hide"]
        XCTAssertEqual(hide.label, "Ẩn")
        keepScreenshot("r17-pet-actions", of: app)
        hide.tap()
        XCTAssertTrue(pet.waitForNonExistence(timeout: 3), "Hide left her on the stage")

        let title = element(app, "chat.title")
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap()
        let visible = element(app, "assistant.card.pet.visible")
        XCTAssertTrue(visible.waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertEqual(visible.label, "Hiện thú cưng")
        XCTAssertEqual(visible.value as? String, "0")
        // The switch sits at the row's trailing end.
        visible.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertTrue(waitFor(3) { (visible.value as? String) == "1" }, boundedHierarchy(app))
        app.swipeDown(velocity: .fast)
        XCTAssertTrue(pet.waitForExistence(timeout: 5), "Show companion did not bring her back")
    }

    /// Gigi's feet. `chat.pet`'s frame is her painted body's hit box (the
    /// content shape, desktop `hit-box.ts`), not her 208-row sprite cell, and
    /// that box ends at her feet (r19 hosted: box 668.3–708.0 over the pill
    /// at 708.0). The cell rows (195 of 208) put them 2.5 pt high.
    @MainActor private func feet(_ pet: XCUIElement) -> CGFloat {
        pet.frame.maxY
    }

    /// PET-SEAT (owner 1 Dec, r17): her feet stand on the
    /// composer's glass, not sunk into it, at the phone's small whole-pixel
    /// size. A hold released in place opens her actions (desktop's click);
    /// a hold and drag carries her, and let go she lands back on the glass.
    @MainActor
    func testCompanionStandsOnTheGlassAndAHoldCarriesHerBackOntoIt() {
        let app = launchChat(ScriptedScenario.chatBubbles.rawValue, extra: [Self.petFlag, "gigi"])
        let pet = element(app, "chat.pet")
        XCTAssertTrue(pet.waitForExistence(timeout: 5), boundedHierarchy(app))
        let pill = element(app, "composer.pill")
        XCTAssertTrue(pill.waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertTrue(waitFor(3) { abs(self.feet(pet) - pill.frame.minY) <= 2 },
                      "feet at \(feet(pet)), glass at \(pill.frame.minY)")
        XCTAssertLessThanOrEqual(pet.frame.height, 72, "the phone draws her small")
        keepScreenshot("pet-seat-gigi", of: app)

        // Her painted idle box is the middle of the cell's lower two thirds.
        let body = pet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
        body.press(forDuration: 0.8)
        let actions = element(app, "chat.pet.actions")
        XCTAssertTrue(actions.waitForExistence(timeout: 3), "a hold in place is desktop's click: \(boundedHierarchy(app))")
        // A tap outside the popover closes it.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
        XCTAssertTrue(actions.waitForNonExistence(timeout: 3))

        let start = pet.frame
        let across: CGFloat = start.midX > app.frame.midX ? -120 : 120
        let grab = pet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
        grab.press(forDuration: 0.8, thenDragTo: grab.withOffset(CGVector(dx: across, dy: -150)))
        XCTAssertFalse(actions.waitForExistence(timeout: 1), "a carry is not a click")
        XCTAssertTrue(waitFor(3) {
            abs(pet.frame.midX - start.midX) > 60 && abs(self.feet(pet) - pill.frame.minY) <= 2
        }, "dropped at \(pet.frame), glass at \(pill.frame.minY)")
        keepScreenshot("pet-seat-dropped", of: app)
    }

    @MainActor
    func testCompanionKeepsTheNewestMessageAndSendReachableAboveTheKeyboard() {
        let app = launchChat(ScriptedScenario.chatKeyboard.rawValue, extra: [
            Self.petFlag, "cookie", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXXL",
        ])
        let pet = element(app, "chat.pet")
        let composer = composerField(app)
        let newest = latest(app)
        XCTAssertTrue(pet.waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertTrue(newest.waitForExistence(timeout: 5), boundedHierarchy(app))
        let original = newest.label
        XCTAssertTrue(composer.waitForExistence(timeout: 5), boundedHierarchy(app))
        composer.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), boundedHierarchy(app))
        let draft = "Kiểm tra nút gửi"
        composer.typeText(draft)

        let send = element(app, AccessibilityID.composerSend)
        XCTAssertTrue(waitFor(5) {
            guard newest.exists, pet.exists, send.exists, keyboard.exists else { return false }
            return newest.label == original && newest.isHittable && !newest.frame.isEmpty
                && newest.frame.minY >= self.visibleTop(app) - Self.framePoints
                // Her tallest standing row (cookie: 85 of 208), not the cell's transparent margin above it.
                && newest.frame.maxY <= pet.frame.minY + pet.frame.height * 85 / 208 + Self.framePoints
                && send.isHittable && send.isEnabled && !send.frame.isEmpty
                && send.frame.maxY <= keyboard.frame.minY + Self.framePoints
        }, boundedHierarchy(app))
        send.tap()
        // The scripted assistant can reply before XCUI samples the transcript,
        // so find the outgoing bubble by its own text after the tap.
        let sent = element(app, AccessibilityID.transcript).descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "message.body.", draft))
            .firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 10), "Sent draft did not appear: \(boundedHierarchy(app))")
    }
}
