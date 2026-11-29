import AtumChat
import XCTest

/// W4-AK2: the place icon beside the assistant's name in the chat title, the
/// Home row and the card, and the companion standing on the composer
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
        let app = launchChat(ScriptedScenario.chatBubbles.rawValue, extra: [Self.placeFlag, "pending"])
        let title = element(app, "chat.title")
        XCTAssertTrue(title.waitForExistence(timeout: 15))
        let value = title.value as? String ?? ""
        for words in placeWords.values {
            XCTAssertFalse(value.contains(words), "a pending read named a place: \(value)")
        }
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
        let composer = element(app, AccessibilityID.composerField)
        if composer.exists {
            XCTAssertLessThanOrEqual(pet.frame.maxY, composer.frame.minY + Self.framePoints,
                                     "the companion is not above the composer")
        }
        keepScreenshot("w4-ak2-pet-gigi", of: app)
        app.terminate()

        for state in ["none", "off", "unavailable", "personal"] {
            let app = launchChat(ScriptedScenario.chatBubbles.rawValue, extra: [Self.petFlag, state])
            XCTAssertTrue(element(app, "chat.title").waitForExistence(timeout: 15))
            XCTAssertFalse(element(app, "chat.pet").waitForExistence(timeout: 2), "\(state) drew a companion")
            app.terminate()
        }
    }
}
