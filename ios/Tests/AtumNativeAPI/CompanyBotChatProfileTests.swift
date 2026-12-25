import AtumChat
import Foundation
import XCTest
@testable import AtumNativeAPI

/// REQ-TEAMSPACE-BOT-PROFILE-HEADER-CLICK-01: the company bot inside Team Space
/// chats (Slack-style clickable profile). Which chats get the bot, which rows
/// are the bot's, the canonical name over a stale Matrix one, and who may edit
/// from the chat's profile surface.
@available(macOS 14.0, *)
final class CompanyBotChatProfileTests: XCTestCase {
    private static let companyA = "d6e07954-be2e-42d0-bcda-7b9efe7e02ce"
    private static let companyB = "a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c5d"
    private static let agent = "@agent-0123456789abcdef0123:atumplatform.com"
    private static let person = "@lan:atumplatform.com"
    private static let privateAgent = "@cos-private-77:atumplatform.com"

    private func view(companyID: String = companyA,
                      displayName: String = "Evelyn",
                      named: Bool = true,
                      owner: Bool = false,
                      enabled: Bool = true) throws -> CompanyBotProfileView {
        try CompanyBotProfileView(
            companyId: NativeID(companyID),
            displayName: displayName,
            customDisplayName: named ? displayName : nil,
            isNamed: named,
            handle: "evelyn_bot",
            handleState: .assigned,
            avatarMxc: nil,
            modelAlias: "openai/gpt-6-luna",
            profileRevision: 4,
            definitionRevision: 2,
            canEdit: owner,
            enabled: enabled,
            agentState: .ready,
            agentUserId: Self.agent,
            definition: owner
                ? try CompanyBotDefinition(soul: "Help the team.", modelAlias: .gpt6Luna,
                                           reasoning: .enabled(effort: .high), skills: [])
                : nil)
    }

    private func identity(_ companyID: String = companyA, profileFor: String = companyA) throws -> CompanyBotIdentity {
        CompanyBotIdentity.resolve(try view(companyID: profileFor), companyID: companyID)
    }

    // MARK: Which chats get the bot

    func testMessageWaitsForBothDismissalsAndEachHandoffIsConsumedOnce() {
        let source = CompanyBotChatPolicy.Scope(accountGeneration: 1, companyID: Self.companyA, roomID: "!channel")
        var profile: CompanyBotChatPolicy.Scope? = source
        var thread: CompanyBotChatPolicy.Scope?
        XCTAssertFalse(CompanyBotChatPolicy.Scope.consumeMessage(&thread, current: source))
        if CompanyBotChatPolicy.Scope.consumeMessage(&profile, current: source) { thread = source }
        XCTAssertFalse(CompanyBotChatPolicy.Scope.consumeMessage(&profile, current: source))
        XCTAssertTrue(CompanyBotChatPolicy.Scope.consumeMessage(&thread, current: source))
        XCTAssertFalse(CompanyBotChatPolicy.Scope.consumeMessage(&thread, current: source))
    }

    func testDismissalDropsMessageAfterSignOutAccountCompanyOrRoomChange() {
        let source = CompanyBotChatPolicy.Scope(accountGeneration: 1, companyID: Self.companyA, roomID: "!channel")
        let destinations: [CompanyBotChatPolicy.Scope?] = [
            nil,
            .init(accountGeneration: 2, companyID: Self.companyA, roomID: "!channel"),
            .init(accountGeneration: 1, companyID: Self.companyB, roomID: "!channel"),
            .init(accountGeneration: 1, companyID: Self.companyA, roomID: "!other")
        ]
        for destination in destinations {
            var pending: CompanyBotChatPolicy.Scope? = source
            XCTAssertFalse(CompanyBotChatPolicy.Scope.consumeMessage(&pending, current: destination))
            XCTAssertNil(pending)
        }
    }

    func testOnlyAVerifiedRoomOfTheOpenCompanyGetsTheBot() {
        XCTAssertTrue(CompanyBotChatPolicy.admits(roomCompanyID: Self.companyA, activeCompanyID: Self.companyA,
                                                  neutralRoomFace: false))
        // Another company's room, a Personal chat (no company) and no open company.
        XCTAssertFalse(CompanyBotChatPolicy.admits(roomCompanyID: Self.companyB, activeCompanyID: Self.companyA,
                                                   neutralRoomFace: false))
        XCTAssertFalse(CompanyBotChatPolicy.admits(roomCompanyID: nil, activeCompanyID: Self.companyA,
                                                   neutralRoomFace: false))
        XCTAssertFalse(CompanyBotChatPolicy.admits(roomCompanyID: "", activeCompanyID: "",
                                                   neutralRoomFace: false))
        XCTAssertFalse(CompanyBotChatPolicy.admits(roomCompanyID: Self.companyA, activeCompanyID: nil,
                                                   neutralRoomFace: false))
    }

    func testAnUnverifiedBotDMClaimNeverGetsTheBot() {
        XCTAssertFalse(CompanyBotChatPolicy.admits(roomCompanyID: Self.companyA, activeCompanyID: Self.companyA,
                                                   neutralRoomFace: true))
    }

    // MARK: Which rows are the bot's

    func testChannelMatchesOnlyTheProfilesAgentUser() throws {
        let bot = try identity()
        XCTAssertTrue(CompanyBotChatPolicy.isBotSender(senderID: Self.agent, isOwn: false, identity: bot,
                                                       isPrivateBotDM: false, neutralRoomFace: false))
        XCTAssertFalse(CompanyBotChatPolicy.isBotSender(senderID: Self.person, isOwn: false, identity: bot,
                                                        isPrivateBotDM: false, neutralRoomFace: false))
        XCTAssertFalse(CompanyBotChatPolicy.isBotSender(senderID: "", isOwn: false, identity: bot,
                                                        isPrivateBotDM: false, neutralRoomFace: false))
    }

    func testMyOwnMessageIsNeverTheBots() throws {
        let bot = try identity()
        XCTAssertFalse(CompanyBotChatPolicy.isBotSender(senderID: Self.agent, isOwn: true, identity: bot,
                                                        isPrivateBotDM: false, neutralRoomFace: false))
        XCTAssertFalse(CompanyBotChatPolicy.isBotSender(senderID: Self.person, isOwn: true, identity: bot,
                                                        isPrivateBotDM: true, neutralRoomFace: false))
    }

    func testPrivateDMIncomingMessagesAreTheBotsEvenWithAPrivateAgentUser() throws {
        // The DM's bot may be a private principal, never the channel bot's Matrix user.
        for bot in [try identity(), CompanyBotIdentity.legacyFallback] {
            XCTAssertTrue(CompanyBotChatPolicy.isBotSender(senderID: Self.privateAgent, isOwn: false, identity: bot,
                                                           isPrivateBotDM: true, neutralRoomFace: false))
        }
    }

    func testNeutralFaceFailsClosed() throws {
        let bot = try identity()
        XCTAssertFalse(CompanyBotChatPolicy.isBotSender(senderID: Self.agent, isOwn: false, identity: bot,
                                                        isPrivateBotDM: false, neutralRoomFace: true))
        XCTAssertFalse(CompanyBotChatPolicy.isBotSender(senderID: Self.privateAgent, isOwn: false, identity: bot,
                                                        isPrivateBotDM: true, neutralRoomFace: true))
    }

    func testAnotherCompanysProfileMatchesNobodyInAChannel() throws {
        // Company B's channel while the store holds company A's profile.
        let foreign = try identity(Self.companyB, profileFor: Self.companyA)
        XCTAssertEqual(foreign.source, .legacyFallback)
        XCTAssertFalse(CompanyBotChatPolicy.isBotSender(senderID: Self.agent, isOwn: false, identity: foreign,
                                                        isPrivateBotDM: false, neutralRoomFace: false))
        // A disabled profile is no profile.
        let disabled = CompanyBotIdentity.resolve(try view(enabled: false), companyID: Self.companyA)
        XCTAssertFalse(CompanyBotChatPolicy.isBotSender(senderID: Self.agent, isOwn: false, identity: disabled,
                                                        isPrivateBotDM: false, neutralRoomFace: false))
    }

    // MARK: Canonical name

    func testCanonicalNameWinsOverAStaleMatrixName() throws {
        let bot = try identity()
        XCTAssertEqual(CompanyBotChatPolicy.senderName(identity: bot, matrixName: "SKINEXA CoS", fallback: "Chief of Staff"),
                       "Evelyn")
        // The server's localized default (unnamed) is still the profile's canonical name.
        let unnamed = CompanyBotIdentity.resolve(try view(displayName: "Trợ lý Skinexa", named: false),
                                                 companyID: Self.companyA)
        XCTAssertEqual(CompanyBotChatPolicy.senderName(identity: unnamed, matrixName: "SKINEXA CoS",
                                                       fallback: "Chief of Staff"), "Trợ lý Skinexa")
    }

    func testLegacyFallbackKeepsTheMatrixNameThenTheFallback() {
        let legacy = CompanyBotIdentity.legacyFallback
        XCTAssertEqual(CompanyBotChatPolicy.senderName(identity: legacy, matrixName: "SKINEXA CoS",
                                                       fallback: "Chief of Staff"), "SKINEXA CoS")
        XCTAssertEqual(CompanyBotChatPolicy.senderName(identity: legacy, matrixName: nil,
                                                       fallback: "Chief of Staff"), "Chief of Staff")
        XCTAssertEqual(CompanyBotChatPolicy.senderName(identity: legacy, matrixName: "",
                                                       fallback: "Chief of Staff"), "Chief of Staff")
    }

    // MARK: Who may edit from the chat's profile surface

    func testChatProfileSurfaceGatesOwnerMemberAndDisabled() throws {
        let owner = try view(owner: true)
        let member = try view(owner: false)
        XCTAssertEqual(CompanyBotEditorAccess.resolve(state: .loaded(owner), profile: owner, canEdit: true,
                                                      companyID: Self.companyA), .owner)
        XCTAssertEqual(CompanyBotEditorAccess.resolve(state: .loaded(member), profile: member, canEdit: false,
                                                      companyID: Self.companyA), .readOnly)
        // A member never sees the definition.
        XCTAssertNil(member.definition)
        // Disabled (404), forbidden (403) and not read yet: the legacy panel, no rows.
        for state in [CompanyBotProfileStore.State.disabled, .forbidden, .idle] {
            XCTAssertEqual(CompanyBotEditorAccess.resolve(state: state, profile: nil, canEdit: false,
                                                          companyID: Self.companyA), .hidden)
        }
        // Another company's chat never edits this company's bot.
        XCTAssertEqual(CompanyBotEditorAccess.resolve(state: .loaded(owner), profile: owner, canEdit: true,
                                                      companyID: Self.companyB), .hidden)
    }
}
