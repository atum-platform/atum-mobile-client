import XCTest
@testable import AtumChat

/// REL-B2: the third-party AI choice is asked once per account, kept on the
/// device, and gates only what reaches assistants.
final class AIProviderConsentTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let name = "AIProviderConsentTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    func testUnansweredUntilRecordedAndPerAccount() {
        let store = AIProviderConsentStore(defaults: defaults())
        XCTAssertNil(store.choice(accountID: "@lan:atum.example"))
        store.record(.declined, accountID: "@lan:atum.example")
        XCTAssertEqual(store.choice(accountID: "@lan:atum.example"), .declined)
        // Another account on the same phone gets its own question.
        XCTAssertNil(store.choice(accountID: "@minh:atum.example"))
        store.record(.allowed, accountID: "@lan:atum.example")
        XCTAssertEqual(store.choice(accountID: "@lan:atum.example"), .allowed)
    }

    /// Sign-out keeps the answer (a fresh store over the same defaults stands
    /// in for the next sign-in), so signing the same account in again never
    /// asks a second time: no consent loop.
    func testAnswerSurvivesSignOutAndSignIn() {
        let shared = defaults()
        AIProviderConsentStore(defaults: shared).record(.declined, accountID: "@lan:atum.example")
        let afterSignIn = AIProviderConsentStore(defaults: shared).choice(accountID: "@lan:atum.example")
        XCTAssertEqual(afterSignIn, .declined)
        XCTAssertFalse(AIProviderConsentPolicy.promptsAfterSignIn(afterSignIn, dismissedThisSession: false))
    }

    func testUnreadableOrEmptyNeverReadsAsAllow() {
        let shared = defaults()
        shared.set("yes", forKey: AIProviderConsentStore.key(accountID: "@lan:atum.example"))
        let store = AIProviderConsentStore(defaults: shared)
        XCTAssertNil(store.choice(accountID: "@lan:atum.example"))
        store.record(.allowed, accountID: "")
        XCTAssertNil(store.choice(accountID: ""))
    }

    func testKeyHoldsNoAccountID() {
        let key = AIProviderConsentStore.key(accountID: "@lan:atum.example")
        XCTAssertTrue(key.hasPrefix(AIProviderConsentStore.keyPrefix))
        XCTAssertFalse(key.contains("lan"))
        XCTAssertEqual(key, AIProviderConsentStore.key(accountID: "@lan:atum.example"))
        XCTAssertNotEqual(key, AIProviderConsentStore.key(accountID: "@minh:atum.example"))
    }

    func testPromptsOnceAfterSignIn() {
        XCTAssertTrue(AIProviderConsentPolicy.promptsAfterSignIn(nil, dismissedThisSession: false))
        XCTAssertFalse(AIProviderConsentPolicy.promptsAfterSignIn(nil, dismissedThisSession: true))
        XCTAssertFalse(AIProviderConsentPolicy.promptsAfterSignIn(.allowed, dismissedThisSession: false))
        XCTAssertFalse(AIProviderConsentPolicy.promptsAfterSignIn(.declined, dismissedThisSession: false))
    }

    func testOnlyAllowReachesAssistants() {
        XCTAssertTrue(AIProviderConsentPolicy.allowsAssistantContent(.allowed))
        XCTAssertFalse(AIProviderConsentPolicy.allowsAssistantContent(.declined))
        XCTAssertFalse(AIProviderConsentPolicy.allowsAssistantContent(nil))
    }

    func testForwardToOwnAssistantNeedsAllow() {
        for choice in [nil, AIProviderConsentChoice.declined] {
            XCTAssertEqual(AIProviderConsentPolicy.forwardScope(.ownAssistant, destination: true, choice: choice),
                           .unavailable)
            // Forwarding out of an assistant chat, and to people, is unchanged.
            XCTAssertEqual(AIProviderConsentPolicy.forwardScope(.ownAssistant, destination: false, choice: choice),
                           .ownAssistant)
            XCTAssertEqual(AIProviderConsentPolicy.forwardScope(.personal, destination: true, choice: choice),
                           .personal)
            XCTAssertEqual(AIProviderConsentPolicy.forwardScope(.company("c1"), destination: true, choice: choice),
                           .company("c1"))
        }
        XCTAssertEqual(AIProviderConsentPolicy.forwardScope(.ownAssistant, destination: true, choice: .allowed),
                       .ownAssistant)
    }
}
