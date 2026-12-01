import XCTest
@testable import AtumChat

/// REL-B4/B2 finalize: the gate covers every room an assistant reads (group
/// and team rooms too), and the answer belongs to the account (Matrix
/// account data), with the device store as its cache.
final class AIProviderConsentScopeTests: XCTestCase {
    private let me = "@lan:atum.example"
    private let myAgent = "@agent-1:atum.example"
    private let friend = "@minh:atum.example"
    private let companyAgent = "@cos-7:atum.example"

    private func defaults() -> UserDefaults {
        let name = "AIProviderConsentScopeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    // MARK: (b) group and agent rooms

    func testOwnAssistantChatIsGated() {
        let context = RoomContext(kind: .assistant, ownUserID: me, agentUserIDs: [myAgent])
        XCTAssertTrue(AIProviderConsentPolicy.gatesRoom(context, memberUserIDs: [me, myAgent], choice: nil))
        XCTAssertTrue(AIProviderConsentPolicy.gatesRoom(context, memberUserIDs: [me, myAgent], choice: .declined))
        XCTAssertFalse(AIProviderConsentPolicy.gatesRoom(context, memberUserIDs: [me, myAgent], choice: .allowed))
    }

    func testGroupWithAnAssistantMemberIsGated() {
        var context = RoomContext(kind: .group, ownUserID: me)
        context.knownAgentUserIDs = [myAgent]
        XCTAssertTrue(AIProviderConsentPolicy.gatesRoom(context, memberUserIDs: [me, friend, myAgent],
                                                        choice: .declined))
        XCTAssertFalse(AIProviderConsentPolicy.gatesRoom(context, memberUserIDs: [me, friend, myAgent],
                                                         choice: .allowed))
    }

    func testGroupOfPeopleOnlyIsNeverGated() {
        var context = RoomContext(kind: .group, ownUserID: me)
        context.knownAgentUserIDs = [myAgent]
        XCTAssertFalse(AIProviderConsentPolicy.gatesRoom(context, memberUserIDs: [me, friend, "@an:x"],
                                                         choice: .declined))
        let person = RoomContext(kind: .person, ownUserID: me)
        XCTAssertFalse(AIProviderConsentPolicy.gatesRoom(person, memberUserIDs: [me, friend], choice: nil))
    }

    func testCompanyAgentRoomsAreGated() {
        // A Team Space private Chief of Staff room.
        let cos = RoomContext(kind: .group, ownUserID: me, isCompanyPrivateCos: true)
        XCTAssertTrue(AIProviderConsentPolicy.gatesRoom(cos, memberUserIDs: [me], choice: .declined))
        // A company channel with the company agent as a member.
        var channel = RoomContext(kind: .group, ownUserID: me)
        channel.companyTurnScope = .channel(threadRoot: nil, binding: nil)
        XCTAssertTrue(AIProviderConsentPolicy.gatesRoom(channel, memberUserIDs: [me, friend, companyAgent],
                                                        companyAgentUserIDs: [companyAgent], choice: nil))
        // The same channel without an agent member is a people room.
        XCTAssertFalse(AIProviderConsentPolicy.gatesRoom(channel, memberUserIDs: [me, friend],
                                                         companyAgentUserIDs: [companyAgent], choice: nil))
    }

    func testAppBotsKeepTheirOwnDisclosure() {
        let moon = RoomContext(kind: .appBot, ownUserID: me, agentUserIDs: ["@moon:atum.example"])
        XCTAssertFalse(AIProviderConsentPolicy.gatesRoom(moon, memberUserIDs: [me, "@moon:atum.example"],
                                                         choice: .declined))
    }

    func testOwnUserIsNeverTheAssistant() {
        var context = RoomContext(kind: .group, ownUserID: me)
        context.knownAgentUserIDs = [me]
        XCTAssertFalse(AIProviderConsentPolicy.gatesRoom(context, memberUserIDs: [me, friend], choice: nil))
    }

    func testForwardIntoAnyAssistantRoomNeedsAllow() {
        XCTAssertEqual(AIProviderConsentPolicy.forwardScope(.personal, destination: true, roomReachesAssistant: true,
                                                            choice: .declined), .unavailable)
        XCTAssertEqual(AIProviderConsentPolicy.forwardScope(.company("c1"), destination: true,
                                                            roomReachesAssistant: true, choice: nil), .unavailable)
        XCTAssertEqual(AIProviderConsentPolicy.forwardScope(.personal, destination: true, roomReachesAssistant: true,
                                                            choice: .allowed), .personal)
        // Forwarding out of such a room, or into a people room, is unchanged.
        XCTAssertEqual(AIProviderConsentPolicy.forwardScope(.personal, destination: false,
                                                            roomReachesAssistant: true, choice: nil), .personal)
        XCTAssertEqual(AIProviderConsentPolicy.forwardScope(.personal, destination: true,
                                                            roomReachesAssistant: false, choice: nil), .personal)
        XCTAssertEqual(AIProviderConsentPolicy.forwardScope(.ownAssistant, destination: true,
                                                            roomReachesAssistant: false, choice: nil), .unavailable)
    }

    // MARK: (c) account scope

    func testAccountRecordRoundTripsAndRejectsDamage() {
        let record = AIProviderConsentRecord(choice: .allowed, updatedAt: 1_764_567_890_123)
        XCTAssertEqual(AIProviderConsentRecord.decode(accountDataJSON: record.accountDataJSON), record)
        XCTAssertNil(AIProviderConsentRecord.decode(accountDataJSON: nil))
        XCTAssertNil(AIProviderConsentRecord.decode(accountDataJSON: "{}"))
        XCTAssertNil(AIProviderConsentRecord.decode(accountDataJSON: "{\"v\":1,\"choice\":\"yes\",\"updated_at\":1}"))
        XCTAssertNil(AIProviderConsentRecord.decode(accountDataJSON: "{\"v\":2,\"choice\":\"allowed\",\"updated_at\":1}"))
        XCTAssertNil(AIProviderConsentRecord.decode(accountDataJSON: "{\"v\":1,\"choice\":\"allowed\"}"))
        XCTAssertNil(AIProviderConsentRecord.decode(accountDataJSON: "not json"))
        XCTAssertEqual(AIProviderConsentRecord.accountDataType, "io.atum.ai_provider_consent")
    }

    func testSyncNewerAnswerWins() {
        let old = AIProviderConsentRecord(choice: .declined, updatedAt: 100)
        let new = AIProviderConsentRecord(choice: .allowed, updatedAt: 200)
        XCTAssertEqual(AIProviderConsentSync.resolve(local: nil, remote: nil), .init())
        // A new phone adopts the account's answer and does not ask again.
        XCTAssertEqual(AIProviderConsentSync.resolve(local: nil, remote: new), .init(adopt: new))
        // A device answer the account lacks is uploaded.
        XCTAssertEqual(AIProviderConsentSync.resolve(local: old, remote: nil), .init(upload: old))
        XCTAssertEqual(AIProviderConsentSync.resolve(local: old, remote: new), .init(adopt: new))
        XCTAssertEqual(AIProviderConsentSync.resolve(local: new, remote: old), .init(upload: new))
        XCTAssertEqual(AIProviderConsentSync.resolve(local: new, remote: new), .init())
        // A tie keeps the account's copy.
        let tie = AIProviderConsentRecord(choice: .declined, updatedAt: 200)
        XCTAssertEqual(AIProviderConsentSync.resolve(local: tie, remote: new), .init(adopt: new))
    }

    func testPreFinalizeDeviceAnswerReadsAsTimeZero() {
        let shared = defaults()
        // r18 wrote only the choice, no time.
        shared.set("declined", forKey: AIProviderConsentStore.key(accountID: me))
        let store = AIProviderConsentStore(defaults: shared)
        XCTAssertEqual(store.record(accountID: me), AIProviderConsentRecord(choice: .declined, updatedAt: 0))
        // Any account answer replaces it.
        let remote = AIProviderConsentRecord(choice: .allowed, updatedAt: 1)
        XCTAssertEqual(AIProviderConsentSync.resolve(local: store.record(accountID: me), remote: remote),
                       .init(adopt: remote))
        store.store(remote, accountID: me)
        XCTAssertEqual(store.choice(accountID: me), .allowed)
        XCTAssertEqual(store.record(accountID: me)?.updatedAt, 1)
        // The cache stays per account.
        XCTAssertNil(store.record(accountID: friend))
    }

    func testPromptWaitsForTheAccountRecord() {
        XCTAssertFalse(AIProviderConsentPolicy.promptsAfterSignIn(nil, dismissedThisSession: false,
                                                                  accountRecordSettled: false))
        XCTAssertTrue(AIProviderConsentPolicy.promptsAfterSignIn(nil, dismissedThisSession: false,
                                                                 accountRecordSettled: true))
    }

    // MARK: (a) wording

    func testEveryPendingKeyResolvesInEveryLocale() {
        for locale in AIConsentPendingCopy.locales {
            for key in AIConsentPendingCopy.Key.allCases {
                let value = AIConsentPendingCopy.tables[locale]?[key]
                XCTAssertNotNil(value, "\(locale) \(key)")
                XCTAssertFalse(value?.isEmpty ?? true, "\(locale) \(key)")
            }
        }
    }

    func testWordingNamesTheProcessorsAndThePeopleChatPromise() {
        let body = AIConsentPendingCopy.text(.body, locale: "en")
        XCTAssertTrue(body.contains("OpenRouter"))
        XCTAssertTrue(body.contains("group"))
        XCTAssertTrue(AIConsentPendingCopy.text(.declineNote, locale: "en").contains("chats with people keep working"))
        XCTAssertTrue(AIConsentPendingCopy.text(.usageDataHelp, locale: "en").contains("PostHog"))
        for locale in AIConsentPendingCopy.locales {
            XCTAssertTrue(AIConsentPendingCopy.text(.body, locale: locale).contains("OpenRouter"), locale)
            XCTAssertTrue(AIConsentPendingCopy.text(.usageDataHelp, locale: locale).contains("PostHog"), locale)
        }
        // An unknown locale falls back to English.
        XCTAssertEqual(AIConsentPendingCopy.text(.title, locale: "fr"), AIConsentPendingCopy.text(.title, locale: "en"))
    }
}
