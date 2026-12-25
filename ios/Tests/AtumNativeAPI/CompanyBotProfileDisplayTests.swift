import AtumChat
import Foundation
import XCTest
@testable import AtumNativeAPI

/// REQ-TEAMSPACE-SLACK-UX-NAMED-BOT-01 Wave M2b: display parity, owner-only
/// gating, preset portraits, editor draft rules and scope teardown.
@available(macOS 14.0, *)
final class CompanyBotProfileDisplayTests: XCTestCase {
    private static let companyA = "d6e07954-be2e-42d0-bcda-7b9efe7e02ce"
    private static let companyB = "a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c5d"
    private static let agent = "@agent-0123456789abcdef0123:atumplatform.com"

    private func view(companyID: String = companyA,
                      named: Bool = true,
                      displayName: String = "Evelyn",
                      handle: String? = "evelyn_bot",
                      handleState: CompanyBotHandleState = .assigned,
                      avatar: String? = "mxc://atumplatform.com/abcDEF123",
                      owner: Bool = true,
                      enabled: Bool = true,
                      revision: Int64 = 3,
                      agentState: CompanyBotAgentState = .ready,
                      soul: String = "Help the team clearly.") throws -> CompanyBotProfileView {
        try CompanyBotProfileView(
            companyId: NativeID(companyID),
            displayName: displayName,
            customDisplayName: named ? displayName : nil,
            isNamed: named,
            handle: handle,
            handleState: handleState,
            avatarMxc: avatar,
            modelAlias: "openai/gpt-6-luna",
            profileRevision: revision,
            definitionRevision: 2,
            canEdit: owner,
            enabled: enabled,
            agentState: agentState,
            agentUserId: Self.agent,
            definition: owner
                ? try CompanyBotDefinition(soul: soul, modelAlias: .gpt6Luna,
                                           reasoning: .enabled(effort: .high),
                                           skills: [CompanyBotSkillRef(name: "notes", sha256: String(repeating: "a", count: 64))])
                : nil)
    }

    // MARK: Display parity

    func testNamedBotShowsCanonicalNameHandleAndPortrait() throws {
        let identity = CompanyBotIdentity.resolve(try view(), companyID: Self.companyA)
        XCTAssertEqual(identity.source, .profile)
        XCTAssertTrue(identity.isNamed)
        XCTAssertEqual(identity.name(fallback: "Chief of Staff"), "Evelyn")
        XCTAssertEqual(identity.displayHandle, "@evelyn_bot")
        XCTAssertNil(identity.pendingHandle)
        XCTAssertEqual(identity.avatarMxc, "mxc://atumplatform.com/abcDEF123")
        XCTAssertNil(identity.stateKey)
    }

    func testUnnamedBotUsesServerDefaultWithoutSuppressingNamingNudge() throws {
        let identity = CompanyBotIdentity.resolve(try view(named: false, displayName: "Skinexa Assistant",
                                                           handle: nil, handleState: .unset, avatar: nil),
                                                  companyID: Self.companyA)
        XCTAssertFalse(identity.isNamed)
        XCTAssertEqual(identity.name(fallback: "Chief of Staff"), "Skinexa Assistant")
        let raw = MentionCandidate(userID: Self.agent, name: "Chief of Staff", handle: "old_bot")
        XCTAssertEqual(identity.decorate([raw]), [MentionCandidate(userID: Self.agent, name: "Skinexa Assistant")])
        XCTAssertNil(identity.displayHandle)
        XCTAssertNil(identity.avatarMxc)
    }

    @MainActor
    func testDisabledPayloadHidesIdentityAndOwnerData() async throws {
        let disabled = try view(enabled: false)
        XCTAssertEqual(CompanyBotIdentity.resolve(disabled, companyID: Self.companyA), .legacyFallback)
        let api = DisplayFakeAPI()
        api.profile = disabled
        let store = CompanyBotProfileStore()
        store.bind(accountID: "account", api: api)
        store.selectCompany(disabled.companyId)
        await store.refresh()
        XCTAssertEqual(store.state, .disabled)
        XCTAssertNil(store.profile)
        XCTAssertFalse(store.canEdit)
        XCTAssertEqual(CompanyBotEditorAccess.resolve(store, companyID: Self.companyA), .hidden)
    }

    func testMissingOrForeignProfileIsLegacyFallback() throws {
        XCTAssertEqual(CompanyBotIdentity.resolve(nil, companyID: Self.companyA), .legacyFallback)
        XCTAssertEqual(CompanyBotIdentity.resolve(try view(), companyID: Self.companyB), .legacyFallback)
        XCTAssertEqual(CompanyBotIdentity.resolve(try view(), companyID: nil), .legacyFallback)
    }

    func testPendingHandleIsNotShownAsMentionable() throws {
        let identity = CompanyBotIdentity.resolve(try view(handleState: .pending, agentState: .preparing),
                                                  companyID: Self.companyA)
        XCTAssertNil(identity.displayHandle)
        let raw = MentionCandidate(userID: Self.agent, name: "Bot", handle: "evelyn_bot")
        XCTAssertNil(identity.decorate([raw]).first?.handle)
        XCTAssertEqual(identity.pendingHandle, "@evelyn_bot")
        XCTAssertEqual(identity.stateKey, .stateSettingUp)
    }

    func testMentionCandidatesCarryBotNameAndHandle() throws {
        let identity = CompanyBotIdentity.resolve(try view(), companyID: Self.companyA)
        let candidates = [MentionCandidate(userID: Self.agent, name: "agent-0123", handle: nil),
                          MentionCandidate(userID: "@alice:atumplatform.com", name: "Alice", handle: "alice")]
        let decorated = identity.decorate(candidates)
        XCTAssertEqual(decorated[0], MentionCandidate(userID: Self.agent, name: "Evelyn", handle: "evelyn_bot"))
        XCTAssertEqual(decorated[1], candidates[1])
        XCTAssertEqual(CompanyBotIdentity.legacyFallback.decorate(candidates), candidates)
        // Nothing is added for a bot that is not a member of the room.
        XCTAssertEqual(identity.decorate([candidates[1]]), [candidates[1]])
    }

    // MARK: Owner vs non-owner gating

    func testOwnerGetsEditorMembersGetReadOnly() throws {
        let owner = try view(owner: true)
        let member = try view(owner: false)
        XCTAssertEqual(CompanyBotEditorAccess.resolve(state: .loaded(owner), profile: owner, canEdit: true,
                                                      companyID: Self.companyA), .owner)
        XCTAssertEqual(CompanyBotEditorAccess.resolve(state: .loaded(member), profile: member, canEdit: false,
                                                      companyID: Self.companyA), .readOnly)
        // A revoked write (canEdit false on the store) never shows the editor.
        XCTAssertEqual(CompanyBotEditorAccess.resolve(state: .loaded(owner), profile: owner, canEdit: false,
                                                      companyID: Self.companyA), .readOnly)
    }

    func testDisabledForbiddenOrForeignHidesEverything() throws {
        let owner = try view()
        XCTAssertEqual(CompanyBotEditorAccess.resolve(state: .disabled, profile: nil, canEdit: false,
                                                      companyID: Self.companyA), .hidden)
        XCTAssertEqual(CompanyBotEditorAccess.resolve(state: .forbidden, profile: nil, canEdit: false,
                                                      companyID: Self.companyA), .hidden)
        XCTAssertEqual(CompanyBotEditorAccess.resolve(state: .failed(.unavailable), profile: nil, canEdit: false,
                                                      companyID: Self.companyA), .hidden)
        XCTAssertEqual(CompanyBotEditorAccess.resolve(state: .loaded(owner), profile: owner, canEdit: true,
                                                      companyID: Self.companyB), .hidden)
    }

    @MainActor
    func testStoreGatingFollowsServerCanEditAndDisabled() async throws {
        let api = DisplayFakeAPI()
        let store = CompanyBotProfileStore()
        store.bind(accountID: "@owner:atumplatform.com", api: api)
        store.selectCompany(try NativeID(Self.companyA))

        api.profile = try view(owner: false)
        await store.refresh()
        XCTAssertEqual(CompanyBotEditorAccess.resolve(store, companyID: Self.companyA), .readOnly)
        XCTAssertNil(store.ownerDefinition)

        store.selectCompany(try NativeID(Self.companyB))
        store.selectCompany(try NativeID(Self.companyA))
        api.profile = nil
        api.failure = CompanyBotProfileWireError.disabled
        await store.refresh()
        XCTAssertEqual(store.state, .disabled)
        XCTAssertEqual(CompanyBotEditorAccess.resolve(store, companyID: Self.companyA), .hidden)
        XCTAssertEqual(CompanyBotIdentity.resolve(store.profile, companyID: Self.companyA), .legacyFallback)
    }

    // MARK: Account / company teardown

    @MainActor
    func testRefreshPublishesRenamePortraitDemotionAndRetirementToOpenChat() async throws {
        let api = DisplayFakeAPI()
        let store = CompanyBotProfileStore()
        store.bind(accountID: "@owner:atumplatform.com", api: api)
        store.selectCompany(try NativeID(Self.companyA))
        var identity = CompanyBotIdentity.legacyFallback
        store.onChange = { [weak store] _ in
            identity = CompanyBotIdentity.resolve(store?.profile, companyID: Self.companyA)
        }
        api.profile = try view(displayName: "SKINEXA CoS", avatar: nil)
        await store.refresh()
        XCTAssertEqual(identity.displayName, "SKINEXA CoS")
        XCTAssertTrue(store.canEdit)

        api.profile = try view(owner: false, revision: 4)
        await store.refresh()
        XCTAssertEqual(identity.displayName, "Evelyn")
        XCTAssertEqual(identity.avatarMxc, "mxc://atumplatform.com/abcDEF123")
        XCTAssertEqual(CompanyBotEditorAccess.resolve(store, companyID: Self.companyA), .readOnly)
        XCTAssertNil(store.ownerDefinition)

        api.failure = CompanyBotProfileWireError.forbidden
        await store.refresh()
        XCTAssertEqual(identity, .legacyFallback)
        XCTAssertEqual(CompanyBotEditorAccess.resolve(store, companyID: Self.companyA), .hidden)
    }

    @MainActor
    func testCompanySwitchPersonalSpaceAndSignOutDropTheIdentity() async throws {
        let api = DisplayFakeAPI()
        api.profile = try view()
        let store = CompanyBotProfileStore()
        store.bind(accountID: "@owner:atumplatform.com", api: api)
        store.selectCompany(try NativeID(Self.companyA))
        await store.refresh()
        XCTAssertEqual(CompanyBotIdentity.resolve(store.profile, companyID: Self.companyA).displayName, "Evelyn")
        XCTAssertEqual(CompanyBotEditorAccess.resolve(store, companyID: Self.companyA), .owner)

        store.selectCompany(try NativeID(Self.companyB))
        XCTAssertNil(store.profile)
        XCTAssertEqual(CompanyBotIdentity.resolve(store.profile, companyID: Self.companyA), .legacyFallback)
        XCTAssertEqual(CompanyBotEditorAccess.resolve(store, companyID: Self.companyB), .hidden)

        store.selectCompany(try NativeID(Self.companyA))
        await store.refresh()
        XCTAssertNotNil(store.profile)
        store.enterPersonalSpace()
        XCTAssertNil(store.profile)
        XCTAssertNil(store.companyID)

        store.selectCompany(try NativeID(Self.companyA))
        await store.refresh()
        store.signOut()
        XCTAssertNil(store.profile)
        XCTAssertNil(store.accountID)
        XCTAssertEqual(CompanyBotEditorAccess.resolve(store, companyID: Self.companyA), .hidden)

        // Another account never sees the first account's bot.
        store.bind(accountID: "@other:atumplatform.com", api: api)
        XCTAssertNil(store.profile)
        XCTAssertEqual(store.state, .idle)
    }

    // MARK: Preset portraits

    func testPresetChoiceOnlyEverWritesMxc() {
        let preset = CompanyBotProfilePresentation.presetPortraits[3]
        XCTAssertEqual(CompanyBotPortraitChoice.preset(preset).patch(uploadedMxc: "mxc://atumplatform.com/Portrait04"),
                       .set("mxc://atumplatform.com/Portrait04"))
        XCTAssertNil(CompanyBotPortraitChoice.preset(preset).patch(uploadedMxc: "https://cdn.example.com/p.png"))
        XCTAssertNil(CompanyBotPortraitChoice.preset(preset).patch(uploadedMxc: nil))
        XCTAssertEqual(CompanyBotPortraitChoice.clear.patch(uploadedMxc: nil), .clear)
        XCTAssertEqual(CompanyBotPortraitChoice.unchanged.patch(uploadedMxc: nil), .unchanged)
    }

    func testPresetSelectionIsAChangeAndClearOnlyWhenAPhotoExists() throws {
        var draft = CompanyBotProfileEditorDraft(profile: try view())
        XCTAssertFalse(draft.hasChanges)
        draft.portrait = .preset(CompanyBotProfilePresentation.defaultPreset(forCompanyID: Self.companyA))
        XCTAssertTrue(draft.portraitChanged)
        let write = try XCTUnwrap(draft.profileWrite(avatarPatch: .set("mxc://atumplatform.com/Preset")))
        XCTAssertEqual(write.avatarMxc, .set("mxc://atumplatform.com/Preset"))
        XCTAssertNil(write.displayName)
        XCTAssertNil(write.definition)

        var bare = CompanyBotProfileEditorDraft(profile: try view(avatar: nil))
        bare.portrait = .clear
        XCTAssertFalse(bare.portraitChanged)
        XCTAssertEqual(CompanyBotProfilePresentation.defaultPresetIndex(forCompanyID: Self.companyA),
                       Int(UInt64("d6e07954", radix: 16)! % 8))
    }

    // MARK: Editor draft

    func testUnchangedLongLegacyNameIsNeverRevalidated() throws {
        let legacy = String(repeating: "L", count: 60)
        var draft = CompanyBotProfileEditorDraft(profile: try view(displayName: legacy))
        XCTAssertNil(draft.nameValidation)
        draft.soul = "Be brief."
        let write = try XCTUnwrap(draft.profileWrite(avatarPatch: .unchanged))
        XCTAssertNil(write.displayName)
        XCTAssertEqual(write.definition?.soul, "Be brief.")
        // Reasoning, skills and model are carried as they are.
        XCTAssertEqual(write.definition?.reasoning, .enabled(effort: .high))
        XCTAssertEqual(write.definition?.skills.count, 1)
        XCTAssertEqual(write.definition?.modelAlias, .gpt6Luna)
        XCTAssertEqual(write.expectedProfileRevision, 3)
        XCTAssertEqual(write.expectedDefinitionRevision, 2)
    }

    func testInvalidNameBlocksSave() throws {
        var draft = CompanyBotProfileEditorDraft(profile: try view())
        draft.displayName = String(repeating: "x", count: 41)
        XCTAssertEqual(draft.nameValidation, .invalid(.tooLong))
        XCTAssertFalse(draft.canSave(check: .idle, cooldownUntil: nil, now: Date(), isSaving: false))
        XCTAssertNil(draft.profileWrite(avatarPatch: .unchanged))
        draft.displayName = "Nova"
        XCTAssertTrue(draft.canSave(check: .idle, cooldownUntil: nil, now: Date(), isSaving: false))
        XCTAssertFalse(draft.canSave(check: .idle, cooldownUntil: nil, now: Date(), isSaving: true))
    }

    func testHandleNeedsAnAvailableCheckForExactlyThatHandleAndNoCooldown() throws {
        var draft = CompanyBotProfileEditorDraft(profile: try view())
        let now = Date(timeIntervalSince1970: 1_000_000)
        draft.handle = "@Nova_Bot"
        let available = CompanyBotProfileStore.HandleCheckState.result(
            try CompanyBotHandleCheckResponse(handle: "nova_bot", available: true, code: nil))
        let otherHandle = CompanyBotProfileStore.HandleCheckState.result(
            try CompanyBotHandleCheckResponse(handle: "evelyn_bot", available: true, code: nil))
        XCTAssertTrue(draft.handleChanged)
        XCTAssertFalse(draft.canSave(check: .idle, cooldownUntil: nil, now: now, isSaving: false))
        XCTAssertFalse(draft.canSave(check: otherHandle, cooldownUntil: nil, now: now, isSaving: false))
        XCTAssertTrue(draft.canSave(check: available, cooldownUntil: nil, now: now, isSaving: false))
        // 30-day rename cooldown: never submit into a guaranteed 429.
        XCTAssertFalse(draft.canSave(check: available, cooldownUntil: now.addingTimeInterval(86_400),
                                     now: now, isSaving: false))
        XCTAssertEqual(draft.handleNote(check: available, cooldownSeconds: 2 * 86_400,
                                        cooldownUntil: now.addingTimeInterval(2 * 86_400),
                                        pendingHandle: nil, now: now),
                       .cooldown(retryAfterSeconds: 2 * 86_400))
        XCTAssertEqual(draft.handleNote(check: available, cooldownSeconds: nil, cooldownUntil: nil,
                                        pendingHandle: nil, now: now), .available(handle: "nova_bot"))
    }

    func testHandleNotesForSuffixInvalidUnavailableReservedAndPending() throws {
        var draft = CompanyBotProfileEditorDraft(profile: try view(handle: nil, handleState: .unset))
        let now = Date()
        draft.handle = "nova"
        XCTAssertEqual(draft.handleNote(check: .idle, cooldownSeconds: nil, cooldownUntil: nil,
                                        pendingHandle: nil, now: now), .suffixRequired)
        draft.handle = "9nova_bot"
        XCTAssertEqual(draft.handleNote(check: .idle, cooldownSeconds: nil, cooldownUntil: nil,
                                        pendingHandle: nil, now: now), .invalid)
        draft.handle = "nova_bot"
        XCTAssertEqual(draft.handleNote(check: .checking(handle: "nova_bot"), cooldownSeconds: nil,
                                        cooldownUntil: nil, pendingHandle: nil, now: now), .checking)
        let taken = CompanyBotProfileStore.HandleCheckState.result(
            try CompanyBotHandleCheckResponse(handle: "nova_bot", available: false, code: .aliasUnavailable))
        XCTAssertEqual(draft.handleNote(check: taken, cooldownSeconds: nil, cooldownUntil: nil,
                                        pendingHandle: nil, now: now), .unavailable(handle: "nova_bot"))
        let reserved = CompanyBotProfileStore.HandleCheckState.result(
            try CompanyBotHandleCheckResponse(handle: "nova_bot", available: false, code: .aliasReserved))
        XCTAssertEqual(draft.handleNote(check: reserved, cooldownSeconds: nil, cooldownUntil: nil,
                                        pendingHandle: nil, now: now), .reserved(handle: "nova_bot"))
        XCTAssertEqual(draft.handleNote(check: .failed(.transportUnavailable), cooldownSeconds: nil,
                                        cooldownUntil: nil, pendingHandle: nil, now: now), .checkFailed)

        let pending = CompanyBotProfileEditorDraft(profile: try view(handleState: .pending))
        XCTAssertEqual(pending.handleNote(check: .idle, cooldownSeconds: nil, cooldownUntil: nil,
                                          pendingHandle: "@evelyn_bot", now: now), .pending(handle: "evelyn_bot"))
    }

    func testConflictRebaseKeepsOwnerEditsAndAdoptsUntouchedFields() throws {
        var draft = CompanyBotProfileEditorDraft(profile: try view(revision: 3))
        draft.soul = "My unsaved instructions."
        let newer = try view(displayName: "Evelyn Two", revision: 5, soul: "Someone else's instructions.")
        draft.rebase(onto: newer)
        XCTAssertEqual(draft.baseline.profileRevision, 5)
        XCTAssertEqual(draft.soul, "My unsaved instructions.")
        XCTAssertEqual(draft.displayName, "Evelyn Two")
        XCTAssertFalse(draft.nameChanged)
        XCTAssertTrue(draft.soulChanged)
        XCTAssertEqual(draft.profileWrite(avatarPatch: .unchanged)?.expectedProfileRevision, 5)

        // An older or foreign answer never moves the baseline.
        draft.rebase(onto: try view(revision: 4))
        XCTAssertEqual(draft.baseline.profileRevision, 5)
        draft.rebase(onto: try view(companyID: Self.companyB, revision: 9))
        XCTAssertEqual(draft.baseline.companyID, Self.companyA)
    }

    func testReopenPreservesHandleAndPresetButRequiresNewAvailabilityAndUpload() throws {
        let preset = CompanyBotProfilePresentation.presetPortraits[0]
        var draft = CompanyBotProfileEditorDraft(profile: try view())
        draft.handle = "@Nova_bot"
        draft.portrait = .preset(preset)
        var reopened = CompanyBotProfileEditorDraft(profile: try view(revision: 4))
        reopened.apply(draft.storeDraft)
        XCTAssertEqual(reopened.handle, "@Nova_bot")
        XCTAssertEqual(reopened.portrait, .preset(preset))
        XCTAssertFalse(reopened.canSave(check: .idle, cooldownUntil: nil, now: Date(), isSaving: false))
        XCTAssertNil(reopened.portrait.patch(uploadedMxc: "https://example.invalid/portrait"))
        XCTAssertNil(reopened.profileWrite(avatarPatch: .set("https://example.invalid/portrait")))
        XCTAssertNil(reopened.profileWrite(avatarPatch: .unchanged))
        XCTAssertEqual(reopened.portrait.patch(uploadedMxc: "mxc://example.invalid/retry"),
                       .set("mxc://example.invalid/retry"))
    }

    func testStoreDraftRoundTripsThroughApply() throws {
        var draft = CompanyBotProfileEditorDraft(profile: try view())
        draft.displayName = "Nova"
        draft.soul = "Draft soul"
        let preserved = draft.storeDraft
        XCTAssertEqual(preserved, CompanyBotProfileDraft(displayName: "Nova", avatarMxc: .unchanged, soul: "Draft soul"))
        var reopened = CompanyBotProfileEditorDraft(profile: try view())
        reopened.apply(preserved)
        XCTAssertEqual(reopened.displayName, "Nova")
        XCTAssertEqual(reopened.soul, "Draft soul")
        XCTAssertNil(CompanyBotProfileEditorDraft(profile: try view()).storeDraft)
    }
}

@MainActor
private final class DisplayFakeAPI: CompanyBotProfileAPI {
    var profile: CompanyBotProfileView?
    var failure: (any Error)?

    func companyBotProfile(companyID: NativeID,
                           isCurrent: @escaping NativeDispatchGate) async throws -> CompanyBotProfileView {
        if let failure { throw failure }
        guard let profile else { throw CompanyBotProfileWireError.unavailable }
        guard profile.companyId == companyID else { throw CompanyBotProfileWireError.unavailable }
        return profile
    }

    func updateCompanyBotProfile(companyID: NativeID,
                                 _ request: CompanyBotProfileWriteRequest,
                                 isCurrent: @escaping NativeDispatchGate) async throws -> CompanyBotProfileView {
        throw CompanyBotProfileWireError.unavailable
    }

    func updateCompanyBotHandle(companyID: NativeID,
                                _ request: CompanyBotHandleWriteRequest,
                                isCurrent: @escaping NativeDispatchGate) async throws -> CompanyBotHandleWriteResponse {
        throw CompanyBotProfileWireError.unavailable
    }

    func checkCompanyBotHandle(companyID: NativeID,
                               handle: String,
                               isCurrent: @escaping NativeDispatchGate) async throws -> CompanyBotHandleCheckResponse {
        throw CompanyBotProfileWireError.unavailable
    }
}
