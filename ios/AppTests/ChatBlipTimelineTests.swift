@testable import AtumMobile
import AtumChat
import AtumNativeAPI
import Observation
import XCTest

@MainActor
final class ChatBlipTimelineTests: XCTestCase {
    private let room = "!room:example.test"
    private let own = "@me:example.test"
    private let agent = "@agent:example.test"
    private let company = "00000000-0000-4000-8000-000000000001"
    private let principal = "00000000-0000-4000-8000-000000000002"
    private let channel = "00000000-0000-4000-8000-000000000003"

    func testRefusedAttachmentRestoresItsCaptionAfterBackAndReopen() async {
        let room = info(RoomContext(kind: .person, ownUserID: own))
        let media = ChatMediaComposerState()
        let first = LiveConversationStore(info: room, mediaComposer: media)
        let reopened = LiveConversationStore(info: room, mediaComposer: media)
        first.onUnsentAfterClose = { reopened.restoreUnsent($0) }
        let source = BlipTimelineSource(items: [])
        await first.attach(source: source)
        let file = OutgoingChatAttachment(id: "file", kind: .file, filePath: "fixture",
                                          filename: "fixture.txt", mimetype: "text/plain", byteSize: 1)
        media.restore([file])
        first.draft = "Original caption"
        first.send()
        first.close() // Back before the source refuses the attachment.
        reopened.draft = "New draft"

        await eventually { await source.sendEvents.last == .stopped }
        XCTAssertEqual(reopened.mediaComposer.takeReadyAttachments(), [file])
        XCTAssertEqual(reopened.draft, "New draft\nOriginal caption")
        reopened.close()
    }

    func testThreadCloseSavesHeldRepliesAndCurrentComposerTextInOrder() {
        let drafts = ThreadUnsentDrafts()
        let root = "$root"
        let first = threadStore(root)
        drafts.present(first, rootID: root)
        first.draft = "Held reply"
        first.send() // Detached. Closing returns this reply to the composer.
        XCTAssertEqual(first.draft, "")
        first.draft = "Still typing"
        drafts.close(first, rootID: root)

        let other = threadStore("$other")
        drafts.present(other, rootID: "$other")
        XCTAssertEqual(other.draft, "")
        drafts.close(other, rootID: "$other")

        let reopened = threadStore(root)
        drafts.present(reopened, rootID: root)
        XCTAssertEqual(reopened.draft, "Held reply\nStill typing")
        drafts.close(reopened, rootID: root)
    }

    func testRefusedThreadReplyReturnsToItsDraftAcrossBackAndReopen() async {
        for reopenBeforeRefusal in [false, true] {
            let drafts = ThreadUnsentDrafts()
            let root = "$root"
            let first = threadStore(root)
            drafts.present(first, rootID: root)
            let (gate, release) = AsyncStream<Void>.makeStream()
            defer { release.finish() }
            let source = BlipTimelineSource(items: [message("prior", sender: agent)],
                                            firstSendGate: gate, refuseFirstSend: true)
            await first.attach(source: source)
            await eventually { first.snapshot.rows.contains { $0.id == "prior" } }
            first.draft = "Reply"
            first.replyTarget = "$prior"
            first.send()
            await eventually { await source.sendEvents == [.began("Reply")] }
            first.draft = "New draft"
            drafts.close(first, rootID: root)

            let reopened = threadStore(root)
            if reopenBeforeRefusal { drafts.present(reopened, rootID: root) }
            release.finish()
            await eventually { await source.sendEvents.last == .stopped }
            if !reopenBeforeRefusal { drafts.present(reopened, rootID: root) }
            XCTAssertEqual(reopened.draft, "New draft\nReply")
            XCTAssertEqual(reopened.replyTarget, "$prior")
            drafts.close(reopened, rootID: root)
        }
    }

    func testRetiredThreadDraftIgnoresLateRestorationAndClose() {
        let drafts = ThreadUnsentDrafts()
        let root = "$root"
        let old = threadStore(root)
        drafts.present(old, rootID: root)
        old.draft = "Prior draft"
        drafts.clear()
        let current = threadStore(root)
        drafts.present(current, rootID: root)
        current.draft = "Current draft"
        old.onUnsentAfterClose?(.init(text: "Late", replyToEventID: "$old"))
        drafts.close(old, rootID: root)
        drafts.close(current, rootID: root)
        let reopened = threadStore(root)
        drafts.present(reopened, rootID: root)
        XCTAssertEqual(reopened.draft, "Current draft")
        XCTAssertNil(reopened.replyTarget)
        drafts.close(reopened, rootID: root)
    }

    private func threadStore(_ root: String) -> LiveConversationStore {
        var roomInfo = info(RoomContext(kind: .group, ownUserID: own))
        roomInfo.threadRootID = root
        return LiveConversationStore(info: roomInfo)
    }

    func testRapidSendsFinishInTapOrderAfterClosingAPublishedChat() async {
        let (gate, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        let store = LiveConversationStore(info: info(RoomContext(kind: .person, ownUserID: own)))
        let source = BlipTimelineSource(items: [message("prior", sender: agent)], firstSendGate: gate)
        await store.attach(source: source)
        await eventually { store.snapshot.rows.contains { $0.id == "prior" } }

        store.draft = "First"
        store.send()
        XCTAssertEqual(store.draft, "")
        store.draft = "Second"
        store.send()
        XCTAssertEqual(store.draft, "")
        store.close()

        await eventually { await source.sendEvents == [.began("First")] }
        release.finish()
        await eventually { await source.sendEvents.last == .stopped }
        let events = await source.sendEvents
        XCTAssertEqual(events, [.began("First"), .finished("First"), .began("Second"), .finished("Second"), .stopped])
    }

    func testDirectoryNameAndUnrelatedBotUpdatesKeepTheTimelineAndProfiles() async {
        let context = RoomContext(kind: .assistant, ownUserID: own, agentUserIDs: [agent])
        let store = LiveConversationStore(info: info(context, names: [agent: "Old name"]), draft: "draft")
        let source = BlipTimelineSource(items: [message("answer", sender: agent)])
        await store.attach(source: source)
        defer { store.close() }
        await eventually { store.snapshot.rows.last?.item.senderName == "Old name" }
        let generation = store.timelineGeneration
        let scroll = store.scrollRequest
        var updated = info(context, names: [agent: "New name"], bots: ["@other:example.test"])
        updated.isMarkedUnread = true // A roster preview refresh does not remap.
        XCTAssertFalse(store.updateRoomInfo(updated))
        await eventually { store.snapshot.rows.last?.item.senderName == "New name" }
        XCTAssertEqual(store.timelineGeneration, generation)
        XCTAssertEqual(store.scrollRequest, scroll)
        XCTAssertEqual(store.draft, "draft")
        let starts = await source.starts
        XCTAssertEqual(starts, 1)
    }

    func testProofGrantRefreshAndExpiryKeepTheThreadTimelineAndReceiptUpdates() async {
        var context = RoomContext(kind: .group, ownUserID: own)
        context.companyTurnScope = .channel(threadRoot: "$root", binding: nil)
        var thread = info(context)
        thread.threadRootID = "$root"
        let store = LiveConversationStore(info: thread)
        let question = message("question", sender: own)
        let source = BlipTimelineSource(items: [question, progress()])
        await store.attach(source: source)
        defer { store.close() }
        await eventually { store.snapshot.rows.contains { $0.id == "line" } }
        let generation = store.timelineGeneration
        let binding = CompanyTurnBinding(companyID: company, agentPrincipal: principal, agentUserID: agent,
                                         roomID: room, audience: .channel(id: channel))
        let lease = CompanyTurnProofLease(lifetime: .seconds(2))
        defer { lease.reset() }
        let revoke: @MainActor @Sendable () -> Void = { store.updateChannelThreadBinding(nil) }
        XCTAssertTrue(lease.arm(from: .now, onExpiry: revoke))
        store.updateChannelThreadBinding(binding)
        await eventually { store.snapshot.rows.last?.id == Projection.typingRowID }
        let bound = store.snapshot
        XCTAssertTrue(lease.arm(from: .now, onExpiry: revoke))
        store.updateChannelThreadBinding(binding)
        XCTAssertEqual(store.snapshot, bound)

        // The same source still delivers an ordinary receipt update.
        var seen = question
        seen.receiptUserIDs = [agent]
        await source.replaceFirst(with: seen)
        await eventually { store.snapshot.rows.first { $0.id == "question" }?.item.receiptUserIDs == [self.agent] }
        XCTAssertEqual(store.timelineGeneration, generation)

        // A failed renewal leaves the previous deadline in charge. Use the
        // clock in the lease to withdraw the footer with no new SDK attach.
        await eventually(seconds: 3) { !store.snapshot.rows.contains { $0.id == Projection.typingRowID } }
        XCTAssertEqual(store.timelineGeneration, generation)
        let starts = await source.starts
        XCTAssertEqual(starts, 1)
    }

    func testUnreadClearFailureRetriesWithoutAnotherReceiptAndStaleTrueCannotRearm() async {
        var roomInfo = info(RoomContext(kind: .person, ownUserID: own))
        roomInfo.isMarkedUnread = true
        let store = LiveConversationStore(info: roomInfo)
        let source = BlipTimelineSource(items: [message("answer", sender: agent)], clearFailures: 1)
        await store.attach(source: source)
        defer { store.close() }
        await eventually { !store.snapshot.rows.isEmpty }
        store.bottomVisible = true
        await eventually { await source.clearAttempts == 2 }
        let receiptsAfterRetry = await source.receipts
        XCTAssertEqual(receiptsAfterRetry.count, 1)

        store.markedUnreadChanged(true)
        try? await Task.sleep(for: .milliseconds(450))
        let attemptsAfterStaleTrue = await source.clearAttempts
        XCTAssertEqual(attemptsAfterStaleTrue, 2)
        store.markedUnreadChanged(false)
        store.markedUnreadChanged(true)
        await eventually { await source.clearAttempts == 3 }
        let receiptsAfterRemark = await source.receipts
        XCTAssertEqual(receiptsAfterRemark.count, 1)
    }

    func testBotLinkEditWithUnchangedWordsReplacesParseAndRefusesItForTheOldRow() async throws {
        let store = LiveConversationStore(info: info(RoomContext(kind: .appBot, ownUserID: own)))
        var item = message("answer", sender: agent)
        item.botAPI = BotAPIMessage(botID: agent, publicMessageID: 1,
                                    formattedBody: #"<a href="https://example.org/before">Message</a>"#)
        let source = BlipTimelineSource(items: [item])
        func nextPublication(_ description: String) -> XCTestExpectation {
            let published = expectation(description: description)
            withObservationTracking {
                _ = store.parsedBodies
            } onChange: {
                published.fulfill()
            }
            return published
        }
        let initial = nextPublication("Publish the first parsed bot message")
        await store.attach(source: source)
        defer { store.close() }
        await fulfillment(of: [initial], timeout: 15)
        let before = try XCTUnwrap(store.snapshot.rows.first { $0.id == item.id })
        XCTAssertEqual(store.parsedBody(for: before)?.runs.compactMap { $0.link?.path }.first, "/before")

        item.botAPI?.formattedBody = #"<a href="https://example.org/after">Message</a>"#
        let edited = nextPublication("Publish the bot message's edited link")
        await source.replaceFirst(with: item)
        await fulfillment(of: [edited], timeout: 15)
        let after = try XCTUnwrap(store.snapshot.rows.first { $0.id == item.id })
        XCTAssertEqual(after.item.botAPI, item.botAPI)
        XCTAssertEqual(before.item.body, after.item.body)
        XCTAssertEqual(store.parsedBody(for: after)?.runs.compactMap { $0.link?.path }.first, "/after")
        XCTAssertNil(store.parsedBody(for: before))
    }

    func testDuplicateDisplayIDParsesTheVisibleWinnerEvenAfterRemoval() async throws {
        let context = RoomContext(kind: .person, ownUserID: own)
        let pipeline = TimelinePipeline(roomID: room, context: context, generation: 1,
                                        calendar: .current, echoAliases: [:])
        let first = message("shared", sender: agent)
        var second = first
        second.body = "Replacement"
        let reset = try await pipeline.apply(.init(diffs: [.reset([first, second])]), now: Date())
        XCTAssertEqual(reset.parsedBodies[first.id]?.body, first.body)
        let removal = try await pipeline.apply(.init(diffs: [.remove(index: 0)]), now: Date())
        XCTAssertEqual(removal.parsedBodies[first.id]?.body, second.body)
        XCTAssertTrue(removal.rowsChanged)
    }

    func testDuplicateTypingNamesDoNotAdvanceTheProjector() async {
        let context = RoomContext(kind: .assistant, ownUserID: own, agentUserIDs: [agent])
        let pipeline = TimelinePipeline(roomID: room, context: context, generation: 1,
                                        calendar: .current, echoAliases: [:])
        let first = await pipeline.setTyping(["Assistant"], now: Date())
        let duplicate = await pipeline.setTyping(["Assistant"], now: Date())
        let cleared = await pipeline.setTyping([], now: Date())
        XCTAssertNotNil(first)
        XCTAssertNil(duplicate)
        XCTAssertEqual(cleared?.projected.sequence, 2)
    }

    // MARK: Slice C1 — App-Chat Anti-Blip & Invalidation Kill Switch

    func testInitialEncryptionResolvesPlainAppBotBeforeAttachAndFailsClosed() async {
        var fetches = 0
        // Roster plain is historical. It cannot override a live positive,
        // or grant any privileges when live verification fails.
        let seeded = await LiveConversationStore.resolveInitialEncryption(
            kind: .appBot, cachedEncryption: nil, infoEncryption: false
        ) { true }
        XCTAssertEqual(seeded, true)
        let conflicting = await LiveConversationStore.resolveInitialEncryption(
            kind: .appBot, cachedEncryption: false, infoEncryption: true
        ) { XCTFail("Encryption must be sticky"); return false }
        XCTAssertEqual(conflicting, true)
        let unverified = await LiveConversationStore.resolveInitialEncryption(
            kind: .appBot, cachedEncryption: false, infoEncryption: false
        ) { nil }
        XCTAssertNil(unverified)

        // Plain app-bot with unknown cache & info resolves before initial attach (single attach).
        let fetchedPlain = await LiveConversationStore.resolveInitialEncryption(
            kind: .appBot, cachedEncryption: nil, infoEncryption: nil
        ) {
            fetches += 1
            return false
        }
        XCTAssertEqual(fetchedPlain, false)
        XCTAssertEqual(fetches, 1)

        // Positive live encryption overrides stale plain info (fail-closed).
        let liveEncrypted = await LiveConversationStore.resolveInitialEncryption(
            kind: .appBot, cachedEncryption: true, infoEncryption: false
        ) {
            fetches += 1
            return false
        }
        XCTAssertEqual(liveEncrypted, true)
        XCTAssertEqual(fetches, 1)

        // Unknown latest encryption stays nil (fail-closed).
        let stillUnknown = await LiveConversationStore.resolveInitialEncryption(
            kind: .appBot, cachedEncryption: nil, infoEncryption: nil
        ) {
            fetches += 1
            return nil
        }
        XCTAssertNil(stillUnknown)
        XCTAssertEqual(fetches, 2)

        // Non-app-bot rooms do not block initial attach when both are nil.
        let personUnknown = await LiveConversationStore.resolveInitialEncryption(
            kind: .person, cachedEncryption: nil, infoEncryption: nil
        ) {
            fetches += 1
            return false
        }
        XCTAssertNil(personUnknown)
        XCTAssertEqual(fetches, 2)
    }

    func testPlainAppBotUpdateRoomInfoAvoidsSpuriousReattachAndFailsClosedOnEncryption() async {
        let context = RoomContext(kind: .appBot, ownUserID: own, agentUserIDs: [agent])
        var initial = info(context, bots: [agent])
        initial.roomIsEncrypted = false
        initial.confirmedMemberUserIDs = [own, agent]
        let store = LiveConversationStore(info: initial)
        XCTAssertNil(store.roomIsEncrypted)
        var welcome = message("welcome", sender: agent)
        welcome.botAPI = BotAPIMessage(botID: agent, publicMessageID: 1)
        let source = BlipTimelineSource(items: [welcome])
        await store.attach(source: source)
        defer { store.close() }
        await eventually { store.snapshot.rows.contains { $0.id == "welcome" } }

        // Same plain room info does not re-attach.
        XCTAssertFalse(store.updateRoomInfo(initial))
        XCTAssertEqual(store.roomIsEncrypted, false)

        // Positive encryption fails closed immediately and requests re-attach.
        var encrypted = initial
        encrypted.roomIsEncrypted = true
        XCTAssertTrue(store.updateRoomInfo(encrypted))
        XCTAssertEqual(store.roomIsEncrypted, true)
        XCTAssertFalse(store.snapshot.rows.contains { $0.id == "welcome" })
        XCTAssertNil(store.parsedBodies["welcome"])
        XCTAssertNil(store.latestChatChipsBotRowID)
        XCTAssertFalse(store.updateRoomInfo(initial))
        XCTAssertEqual(store.roomIsEncrypted, true)
    }

    func testChatChipsMirrorsStayIsolatedDuringStreamingAndReceiptUpdates() async {
        let context = RoomContext(kind: .appBot, ownUserID: own, agentUserIDs: [agent])
        var roomInfo = info(context, bots: [agent])
        roomInfo.roomIsEncrypted = false
        roomInfo.confirmedMemberUserIDs = [own, agent]
        let store = LiveConversationStore(info: roomInfo)
        let firstBot = message("bot-1", sender: agent)
        let source = BlipTimelineSource(items: [firstBot])
        await store.attach(source: source)
        defer { store.close() }
        await eventually { store.latestChatChipsBotRowID == "bot-1" && store.confirmedZeroOwnMessages }

        final class Flag: @unchecked Sendable { var value = false }
        let invalidated = Flag()
        withObservationTracking {
            _ = store.latestChatChipsBotRowID
            _ = store.confirmedZeroOwnMessages
        } onChange: {
            invalidated.value = true
        }

        // In-place streaming edit + receipt on the same bot row must NOT invalidate composer mirrors.
        var streamed = firstBot
        streamed.body = "Message streaming token..."
        streamed.isEdited = true
        streamed.receiptUserIDs = [own]
        await source.replaceFirst(with: streamed)
        await eventually { store.snapshot.rows.first { $0.id == "bot-1" }?.item.body == "Message streaming token..." }
        XCTAssertFalse(invalidated.value, "streaming edit/receipt invalidated chips stored mirrors")
        XCTAssertEqual(store.latestChatChipsBotRowID, "bot-1")
        XCTAssertTrue(store.confirmedZeroOwnMessages)

        // A new bot row advances `latestChatChipsBotRowID` while `confirmedZeroOwnMessages` stays true.
        await source.append(message("bot-2", sender: agent))
        await eventually { store.latestChatChipsBotRowID == "bot-2" }
        XCTAssertTrue(store.confirmedZeroOwnMessages)

        var redacted = message("bot-2", sender: agent)
        redacted.kind = .placeholder(.redacted)
        await source.replaceLast(with: redacted)
        await eventually { store.latestChatChipsBotRowID == "bot-1" }
        store.draft = "Hello"
        store.send()
        XCTAssertFalse(store.confirmedZeroOwnMessages, "the tap must not flash starters before local echo")

        // An own message flips `confirmedZeroOwnMessages` to false.
        await source.append(message("me-1", sender: own))
        await eventually { store.snapshot.rows.contains { $0.id == "me-1" } }
        XCTAssertFalse(store.confirmedZeroOwnMessages)
        XCTAssertEqual(store.latestChatChipsBotRowID, "bot-1")

        store.close()
        XCTAssertNil(store.latestChatChipsBotRowID)
        XCTAssertFalse(store.confirmedZeroOwnMessages)
    }

    func testChipsOneShotNextExpirySelectsEarliestVisibleDynamicChip() {
        let gate = AppBotChatChipsRouteGate(launchableRouteIDs: ["home"], purchaseRouteID: "checkout")
        let chips = [
            AppBotChatChip(instanceID: "chip_expired_12345678", chipID: "c0", label: "Old",
                           expiresAt: 900, dismissible: false, kind: .reply(text: "old")),
            AppBotChatChip(instanceID: "chip_url_123456789012", chipID: "c1", label: "Web",
                           expiresAt: 1_200, dismissible: false, kind: .url),
            AppBotChatChip(instanceID: "chip_blocked_12345678", chipID: "c2", label: "Buy",
                           expiresAt: 1_300, dismissible: false, kind: .route(routeID: "checkout", startParam: nil)),
            AppBotChatChip(instanceID: "chip_hidden_123456789", chipID: "c3", label: "Hidden",
                           expiresAt: 1_400, dismissible: true, kind: .reply(text: "hidden")),
            AppBotChatChip(instanceID: "chip_late_12345678901", chipID: "c4", label: "Later",
                           expiresAt: 5_000, dismissible: false, kind: .reply(text: "later")),
            AppBotChatChip(instanceID: "chip_soon_12345678901", chipID: "c5", label: "Soon",
                           expiresAt: 2_500, dismissible: false, kind: .route(routeID: "home", startParam: nil)),
        ]
        let response = AppBotChatChipsResponse(revision: 3, cleared: false, chips: chips)
        let hidden: Set<String> = ["chip_hidden_123456789"]
        XCTAssertEqual(AppBotChatChipsStrip.nextExpiryMs(response: response, hidden: hidden, gate: gate, nowMs: 1_000), 2_500)
        XCTAssertEqual(AppBotChatChipsStrip.nextExpiryMs(response: response, hidden: hidden, gate: gate, nowMs: 2_500), 5_000)
        XCTAssertNil(AppBotChatChipsStrip.nextExpiryMs(response: response, hidden: hidden, gate: gate, nowMs: 5_000))
        XCTAssertNil(AppBotChatChipsStrip.nextExpiryMs(response: nil, hidden: [], gate: gate, nowMs: 1_000))
    }

    func testCanonicalAppBotRoomCacheHitsAndInvalidates() {
        var cache = AppBotCanonicalRoomCache()
        XCTAssertNil(cache.roomID(accountGeneration: 1, slug: "alpha"))
        cache.store("!alpha:example.test", accountGeneration: 1, slug: "alpha")
        cache.store("!beta:example.test", accountGeneration: 1, slug: "beta")
        XCTAssertEqual(cache.roomID(accountGeneration: 1, slug: "alpha"), "!alpha:example.test")
        XCTAssertNil(cache.roomID(accountGeneration: 2, slug: "alpha"))

        cache.invalidate(accountGeneration: 1, slug: "alpha")
        XCTAssertNil(cache.roomID(accountGeneration: 1, slug: "alpha"))
        XCTAssertEqual(cache.roomID(accountGeneration: 1, slug: "beta"), "!beta:example.test")

        cache.invalidateAll()
        XCTAssertNil(cache.roomID(accountGeneration: 1, slug: "beta"))
    }

    func testPerRowBotReplyActiveAndNoticeProjectionParityAndBoxedEquality() {
        let olderRow = ChatRow(item: message("old", sender: agent))
        let latestRow = ChatRow(item: message("new", sender: agent))
        let olderInactive = ChatRowView(row: olderRow, kind: .appBot, roomTitle: "Bot", parsed: nil,
                                        isBotReplyActive: false)
        let olderStillInactive = ChatRowView(row: olderRow, kind: .appBot, roomTitle: "Bot", parsed: nil,
                                             isBotReplyActive: false)
        let latestActive = ChatRowView(row: latestRow, kind: .appBot, roomTitle: "Bot", parsed: nil,
                                       isBotReplyActive: true)
        let latestRetired = ChatRowView(row: latestRow, kind: .appBot, roomTitle: "Bot", parsed: nil,
                                        isBotReplyActive: false)
        XCTAssertEqual(olderInactive, olderStillInactive)
        XCTAssertNotEqual(latestActive, latestRetired)

        let app = AppBotPresentation(
            appID: "app-1", slug: "sample", botUserID: agent, name: "Sample",
            subtitle: nil, avatarURL: URL(string: "https://example.org/a.png")!, avatarSHA256: "abc",
            accentHex: nil, verification: nil, purchaseRouteID: "billing", setupComplete: false
        )
        let activeTaps = BotAPIRichTaps(row: latestRow, kind: .appBot, app: app, isReplyActive: true)
        let inactiveTaps = BotAPIRichTaps(row: olderRow, kind: .appBot, app: app, isReplyActive: false)
        let replyButton = BotAPIRichMessage.Button.reply(label: "Yes", text: "Yes")
        let purchaseRoute = BotAPIRichMessage.Button.route(
            label: "Upgrade",
            target: .init(routeID: "billing", startParam: nil, fallbackURL: URL(string: "https://example.org/help")!)
        )
        XCTAssertEqual(BotAPIRichMessage.availability(of: replyButton, in: activeTaps.context), .enabled)
        XCTAssertEqual(BotAPIRichMessage.availability(of: replyButton, in: inactiveTaps.context), .disabled)
        XCTAssertEqual(BotAPIRichMessage.availability(of: purchaseRoute, in: activeTaps.context), .hidden)

        // Stable card/button IDs stay deterministic and collision-safe for duplicates.
        let dupCards = [
            BotAPIRichMessage.Card(id: "card-a", title: "One"),
            BotAPIRichMessage.Card(id: "card-a", title: "One"),
            BotAPIRichMessage.Card(title: "Two"),
        ]
        let cardIDs = BotAPIRichStableID.cards(dupCards, rowID: "r1").map(\.id)
        XCTAssertEqual(Set(cardIDs).count, 3)
        XCTAssertEqual(cardIDs, BotAPIRichStableID.cards(dupCards, rowID: "r1").map(\.id))

        let duplicate = BotAPIRichMessage.VisibleButton(button: replyButton, isEnabled: true)
        let buttons = BotAPIRichStableID.buttons([duplicate, duplicate], scope: "keyboard")
        XCTAssertEqual(Set(buttons.map(\.id)).count, 2)

        // Synchronous AppBotNoticeProjectionCache matches AppBotNoticeProjection.displays 1:1.
        let catalog = AppBotCatalogPresentation(appsByBotUserID: [agent: app], roomIDBySlug: ["sample": room])
        let noticeJSON = """
        {"sender":"\(agent)","type":"m.room.message","content":{"msgtype":"m.notice","body":"Setup needed",
        "io.atum.app_bot":{"v":1,"kind":"notice","app_id":"app-1","turn_id":null,
        "code":"needs_setup","action":{"kind":"open_setup","app":"sample"}}}}
        """
        let noticeItem = ChatItem(id: "n1", kind: .notice, sender: agent, timestamp: Date(),
                                  eventOrTransactionId: .event("$n1"), body: "Setup needed",
                                  appBotMeta: noticeJSON)
        let rows = [ChatRow(item: noticeItem), latestRow]
        let cache = AppBotNoticeProjectionCache()
        let cached = cache.displays(rows: rows, catalog: catalog, roomID: room, roomIsEncrypted: false)
        let direct = AppBotNoticeProjection.displays(.init(rows: [ChatRow(item: noticeItem)],
                                                           catalog: catalog, roomID: room, roomIsEncrypted: false))
        XCTAssertEqual(cached, direct)
        XCTAssertEqual(cached["n1"]?.action, .openSetup(app: "sample"))
        // Encrypted room fails closed even with cached plain display.
        XCTAssertTrue(cache.displays(rows: rows, catalog: catalog, roomID: room, roomIsEncrypted: true).isEmpty)

        // Reference-boxed closure wrappers preserve equality across handler updates.
        let loader = ChatThumbnailLoader { _, _ in nil }
        XCTAssertEqual(loader, loader)
        XCTAssertNotEqual(loader, ChatThumbnailLoader { _, _ in nil })
        let openAction = CompanyBotOpenAction {}
        let firstRows = CompanyBotChatRows(companyID: company, identity: .legacyFallback,
                                           isPrivateBotDM: false, openAction: openAction)
        openAction.handler = {}
        let secondRows = CompanyBotChatRows(companyID: company, identity: .legacyFallback,
                                            isPrivateBotDM: false, openAction: openAction)
        XCTAssertEqual(firstRows, secondRows)
    }

    func testItemMapperBotParseCacheHitsOnReceiptDiffAndInvalidatesOnChangeOrReset() {
        var cache = ItemMapperBotParseCache(capacity: 2)
        var calls = 0
        let expected = BotAPIMessage(botID: agent, publicMessageID: 7, formattedBody: "<b>Hi</b>")
        func key(body: String = "Hi", edited: Bool = false, encrypted: Bool = false,
                 raw: String = "payload") -> ItemMapperBotParseCache.Key {
            .init(uniqueID: "u1", body: body, isEdited: edited, roomIsEncrypted: encrypted,
                  sender: agent, event: .event("$u1"), timestamp: 123, kind: .message, envelope: Data(raw.utf8))
        }
        let baseKey = key()

        let first = cache.value(for: baseKey) {
            calls += 1
            return .init(botAPI: expected, appBotMeta: nil)
        }
        // Receipt / reaction / local send-state `.set` diff with same key hits cache.
        let second = cache.value(for: baseKey) {
            calls += 1
            return .init(botAPI: nil, appBotMeta: nil)
        }
        XCTAssertEqual(first.botAPI, expected)
        XCTAssertEqual(second.botAPI, expected)
        XCTAssertEqual(calls, 1)

        // Body change misses cache.
        let bodyChanged = key(body: "Hi!")
        _ = cache.value(for: bodyChanged) {
            calls += 1
            return .init(botAPI: expected, appBotMeta: nil)
        }
        XCTAssertEqual(calls, 2)

        // Edit flag or encryption change misses cache (and evicts oldest due to capacity = 2).
        let editedKey = key(edited: true)
        _ = cache.value(for: editedKey) {
            calls += 1
            return .init(botAPI: expected, appBotMeta: nil)
        }
        XCTAssertEqual(calls, 3)
        XCTAssertEqual(cache.count, 2)

        let encryptedKey = key(edited: true, encrypted: true)
        _ = cache.value(for: encryptedKey) {
            calls += 1
            return .init(botAPI: nil, appBotMeta: nil)
        }
        XCTAssertEqual(calls, 4)

        // Edit #2 changes the action alone. No identity, text or timestamp change.
        let replacement = cache.value(for: key(edited: true, raw: "new action")) {
            .init(botAPI: nil, appBotMeta: nil)
        }
        XCTAssertNil(replacement.botAPI)
        XCTAssertEqual(cache.count, 2)

        // Clear (on reset) empties cache.
        cache.clear()
        XCTAssertEqual(cache.count, 0)
        _ = cache.value(for: editedKey) {
            calls += 1
            return .init(botAPI: expected, appBotMeta: nil)
        }
        XCTAssertEqual(calls, 5)
    }

    private func eventually(seconds: Double = 2, file: StaticString = #filePath, line: UInt = #line,
                            _ matches: () async -> Bool) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
        while ContinuousClock.now < deadline {
            if await matches() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Expected the timeline update", file: file, line: line)
    }

    private func info(_ context: RoomContext, names: [String: String] = [:],
                      bots: Set<String> = []) -> ConversationRoomInfo {
        ConversationRoomInfo(roomID: room, title: "Room", context: context, knownNames: names,
                             catalogBotUserIDs: bots, languageCode: "en", confirmedMemberUserIDs: [agent])
    }

    private func message(_ id: String, sender: String) -> ChatItem {
        ChatItem(id: id, kind: .message, sender: sender, senderName: "Profile", isOwn: sender == own,
                 timestamp: Date(), eventOrTransactionId: .event("$" + id), body: "Message")
    }

    private func progress() -> ChatItem {
        var item = ChatItem(id: "line", kind: .notice, sender: agent, timestamp: Date(),
                            eventOrTransactionId: .event("$line"), body: "Company update",
                            replyTo: "$question", threadRoot: "$root")
        let json = """
        {"msgtype":"m.notice","body":"Company update","m.relates_to":{"rel_type":"m.thread","event_id":"$root",
         "is_falling_back":false,"m.in_reply_to":{"event_id":"$question"}},
         "io.atum.progress":{"profile":"atum.agent-turns/1.6","scope":"company","companyId":"\(company)",
         "agentPrincipal":"\(principal)","audience":{"kind":"channel","channelId":"\(channel)"},
         "roomId":"\(room)","threadRootEventId":"$root","revision":0,"phase":"working","kind":"todo",
         "taskId":"00000000-0000-4000-8000-000000000006","invocationId":"00000000-0000-4000-8000-000000000007"}}
        """
        AtumTurnMarkers.parse(json: json).apply(to: &item)
        return item
    }
}

private actor BlipTimelineSource: UnreadFlagTimelineSource {
    private enum ClearError: Error { case temporary }
    enum SendEvent: Equatable, Sendable { case began(String), finished(String), stopped }
    nonisolated let outputs: AsyncStream<ChatTimelineOutput>
    private let continuation: AsyncStream<ChatTimelineOutput>.Continuation
    private let items: [ChatItem]
    private let clearFailures: Int
    private let firstSendGate: AsyncStream<Void>?
    private let refuseFirstSend: Bool
    private(set) var sendEvents = [SendEvent]()
    private(set) var starts = 0
    private(set) var clearAttempts = 0
    private(set) var receipts = [ChatReceipt]()

    init(items: [ChatItem], clearFailures: Int = 0, firstSendGate: AsyncStream<Void>? = nil,
         refuseFirstSend: Bool = false) {
        self.items = items
        self.clearFailures = clearFailures
        self.firstSendGate = firstSendGate
        self.refuseFirstSend = refuseFirstSend
        (outputs, continuation) = AsyncStream.makeStream(of: ChatTimelineOutput.self)
    }

    func start() {
        starts += 1
        continuation.yield(.batch(.init(diffs: [.reset(items)])))
        continuation.yield(.pagination(.idle(hitTimelineStart: true)))
    }

    func stop() {
        sendEvents.append(.stopped)
        continuation.finish()
    }
    func replaceFirst(with item: ChatItem) { continuation.yield(.batch(.init(diffs: [.set(index: 0, item: item)]))) }
    func replaceLast(with item: ChatItem) { continuation.yield(.batch(.init(diffs: [.set(index: 1, item: item)]))) }
    func append(_ item: ChatItem) { continuation.yield(.batch(.init(diffs: [.pushBack(item)]))) }
    func sendReceipt(_ receipt: ChatReceipt) { receipts.append(receipt) }
    func clearUnreadFlag() throws {
        clearAttempts += 1
        if clearAttempts <= clearFailures { throw ClearError.temporary }
    }

    func send(text: String, replyTo eventID: String?) async throws {
        let isFirst = sendEvents.isEmpty
        sendEvents.append(.began(text))
        if isFirst, let firstSendGate {
            var iterator = firstSendGate.makeAsyncIterator()
            _ = await iterator.next()
        }
        if isFirst, refuseFirstSend { throw CancellationError() }
        sendEvents.append(.finished(text))
    }
    func edit(_ item: ChatEventRef, text: String) async throws {}
    func redact(_ item: ChatEventRef) async throws {}
    func toggleReaction(_ item: ChatEventRef, key: String) async throws {}
    func isSendQueueEnabled() async -> Bool { true }
    func enableSendQueue() async {}
    func retrySend(_ item: ChatEventRef) async throws {}
    func abortSend(_ item: ChatEventRef) async throws {}
    func paginateBackwards(numEvents: UInt16) async throws -> Bool { true }
    func fetchReplyDetails(eventID: String) async {}
}
