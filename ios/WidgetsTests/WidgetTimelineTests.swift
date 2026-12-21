import AtumExtensionCore
import WidgetKit
import XCTest

/// widgets.md §3.4 and §2.7: one read per timeline, identity only for Home Screen families,
/// `[now, observedAt + 6 h]` with `.never`, the `>=` old boundary and the gallery fixture.
final class WidgetTimelineTests: XCTestCase {
    private let now = WidgetFixtures.referenceDate
    private let systemFamilies: [WidgetFamily] = [.systemSmall, .systemMedium, .systemLarge]
    private let accessoryFamilies: [WidgetFamily] = [.accessoryInline, .accessoryCircular, .accessoryRectangular]

    // MARK: Entry dates and policy

    func testEntryDatesAddTheOldBoundaryOnlyWhenItIsInTheFuture() {
        let oldAfter = WidgetSnapshot.oldAfter
        XCTAssertEqual(WidgetTimelineBuilder.entryDates(now: now, observedAt: now),
                       [now, now.addingTimeInterval(oldAfter)])
        XCTAssertEqual(WidgetTimelineBuilder.entryDates(now: now, observedAt: now.addingTimeInterval(-oldAfter + 1)),
                       [now, now.addingTimeInterval(1)])
        XCTAssertEqual(WidgetTimelineBuilder.entryDates(now: now, observedAt: now.addingTimeInterval(-oldAfter)), [now])
        XCTAssertEqual(WidgetTimelineBuilder.entryDates(now: now, observedAt: now.addingTimeInterval(-oldAfter - 1)), [now])
        XCTAssertEqual(WidgetTimelineBuilder.entryDates(now: now, observedAt: nil), [now])
    }

    func testPolicyIsNever() {
        XCTAssertEqual(String(describing: WidgetTimelineBuilder.policy), String(describing: TimelineReloadPolicy.never))
    }

    func testOldBoundaryIsInclusiveAtSixHours() {
        let observed = now
        let counts = WidgetFixtures.counts(total: 3, chats: WidgetFixtures.galleryChats, observedAt: observed)
        let sixHours = WidgetSnapshot.oldAfter
        XCTAssertFalse(WidgetCountsContent(counts, now: observed.addingTimeInterval(sixHours - 1)).isOld)
        XCTAssertTrue(WidgetCountsContent(counts, now: observed.addingTimeInterval(sixHours)).isOld)
        XCTAssertTrue(WidgetCountsContent(counts, now: observed.addingTimeInterval(sixHours + 1)).isOld)
    }

    func testFreshTimelineTurnsOldAtExactlySixHoursWithoutAReload() {
        let entries = WidgetTimelineBuilder.chatsEntries(read: WidgetFixtures.read(.normal, now: now), family: .systemMedium,
                                                         now: now) { _, _, _ in nil }
        XCTAssertEqual(entries.map(\.date), [now, now.addingTimeInterval(WidgetSnapshot.oldAfter)])
        XCTAssertEqual(entries.map(\.counts.isOld), [false, true])
        XCTAssertEqual(entries[0].roster, entries[1].roster, "both entries come from the same read")
    }

    func testStaleSnapshotProducesOneOldEntry() {
        let entries = WidgetTimelineBuilder.chatsEntries(read: WidgetFixtures.read(.stale, now: now), family: .systemLarge,
                                                         now: now) { _, _, _ in nil }
        XCTAssertEqual(entries.count, 1)
        XCTAssertTrue(entries[0].counts.isOld)
        XCTAssertEqual(entries[0].counts.observedAt, now.addingTimeInterval(-WidgetSnapshot.oldAfter))
    }

    // MARK: One read, identity only where it is shown

    func testChatsProviderReadsOncePerTimelineAndRequestsIdentityOnlyForSystemFamilies() {
        for family in systemFamilies + accessoryFamilies {
            let reader = FixtureSnapshotReader(WidgetFixtures.read(.normal, now: now))
            let provider = ChatsTimelineProvider(makeReader: { reader }, now: { [now] in now })
            let entries = provider.entries(family: family, isPreview: false)
            XCTAssertEqual(reader.identityRequests, [WidgetTimelineBuilder.includesIdentity(family)], "\(family)")
            XCTAssertEqual(entries.count, 2, "\(family)")
            if family.isAccessory {
                XCTAssertTrue(entries.allSatisfy { $0.roster == nil }, "accessories are counts-only: \(family)")
            } else {
                XCTAssertNotNil(entries[0].roster, "\(family)")
            }
        }
    }

    func testChatProviderReadsOnceAndAccessoryNeverCarriesIdentity() {
        for family: WidgetFamily in [.systemSmall, .accessoryCircular] {
            let reader = FixtureSnapshotReader(WidgetFixtures.read(.normal, now: now))
            let provider = ChatTimelineProvider(makeReader: { reader }, now: { [now] in now })
            let entries = provider.entries(family: family, configured: nil, isPreview: false)
            XCTAssertEqual(reader.identityRequests, [family == .systemSmall], "\(family)")
            let target = try? XCTUnwrap(entries.first?.target)
            XCTAssertEqual(target?.roomKey, WidgetFixtures.atumChat.key(), "nil configuration resolves to Atum")
            XCTAssertEqual(target?.identity != nil, family == .systemSmall, "\(family)")
        }
    }

    func testIncludesIdentityOnlyForHomeScreenFamilies() {
        XCTAssertTrue(systemFamilies.allSatisfy(WidgetTimelineBuilder.includesIdentity))
        XCTAssertFalse(accessoryFamilies.contains(where: WidgetTimelineBuilder.includesIdentity))
    }

    // MARK: States

    func testEveryScenarioProducesTheExpectedStateForEveryFamily() {
        let expected: [WidgetFixtures.Scenario: WidgetCountsContent.Status] = [
            .signedOut: .signedOut, .empty: .empty, .normal: .ready, .caughtUp: .ready, .mentions: .ready,
            .quietDot: .ready, .capped: .ready, .longName: .ready, .locked: .ready, .stale: .ready,
        ]
        for scenario in WidgetFixtures.Scenario.allCases {
            for family in systemFamilies + accessoryFamilies {
                let reader = FixtureSnapshotReader(WidgetFixtures.read(scenario, now: now))
                let entry = ChatsTimelineProvider(makeReader: { reader }, now: { [now] in now })
                    .entries(family: family, isPreview: false)[0]
                XCTAssertEqual(entry.counts.status, expected[scenario], "\(scenario) \(family)")
                let identityExpected = !family.isAccessory && ![.signedOut, .locked].contains(scenario)
                XCTAssertEqual(entry.roster != nil, identityExpected, "\(scenario) \(family)")
            }
        }
    }

    func testSignedOutWhenTheStoreIsUnavailable() {
        let entries = ChatsTimelineProvider(makeReader: { nil }, now: { [now] in now })
            .entries(family: .systemSmall, isPreview: false)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].counts, .signedOut)
        XCTAssertNil(entries[0].roster)
    }

    func testTotalIsTheAuthoritativeAppIconCountNotTheSumOfMarks() {
        let counts = WidgetFixtures.counts(total: 140, chats: [WidgetFixtures.atumChat])
        XCTAssertEqual(WidgetCountsContent(counts, now: now).total, 140)
        XCTAssertEqual(WidgetFormat.count(140), "99+")
        XCTAssertEqual(WidgetFormat.count(99), "99")
        XCTAssertEqual(WidgetFormat.count(0), "0")
    }

    // MARK: Gallery and placeholder

    func testGalleryPreviewUsesTheSyntheticFixtureEvenWhenSignedIn() {
        let realChat = WidgetFixtures.Chat(name: "Real Person", kind: .person, mark: .count(7))
        let real: WidgetSnapshot.Read = (WidgetFixtures.counts(total: 42, chats: [realChat]),
                                         WidgetFixtures.identity(chats: [realChat]))
        for family in systemFamilies + accessoryFamilies {
            let reader = FixtureSnapshotReader(real)
            let entries = ChatsTimelineProvider(makeReader: { reader }, now: { [now] in now })
                .entries(family: family, isPreview: true)
            XCTAssertEqual(reader.identityRequests, [], "the gallery never reads the snapshot")
            XCTAssertEqual(entries.count, 1)
            XCTAssertEqual(entries[0].counts.total, WidgetFixtures.galleryTotal)
            XCTAssertFalse(entries[0].roster?.contains { $0.name == "Real Person" } ?? false)
        }
        let reader = FixtureSnapshotReader(real)
        let chat = ChatTimelineProvider(makeReader: { reader }, now: { [now] in now })
            .entries(family: .systemSmall, configured: nil, isPreview: true)[0]
        XCTAssertEqual(reader.identityRequests, [])
        XCTAssertEqual(chat.target?.identity?.name, "Atum")
    }

    func testGalleryFixtureHasTheFourSyntheticChatsWithMonogramFaces() {
        let large = WidgetFixtures.chatsEntry(family: .systemLarge, date: now)
        XCTAssertEqual(large.roster?.map(\.name), ["Atum", "Lan", "Minh", "Team"])
        XCTAssertTrue(large.roster?.allSatisfy { $0.face == nil } ?? false, "monogram faces only")
        XCTAssertEqual(large.counts.total, 3)
        XCTAssertNil(WidgetFixtures.chatsEntry(family: .accessoryCircular, date: now).roster)
        XCTAssertTrue(WidgetFixtures.chatsEntry(family: .systemSmall, date: now, isPlaceholder: true).isPlaceholder)
        XCTAssertTrue(WidgetFixtures.chatEntry(date: now, isPlaceholder: true).isPlaceholder)
        XCTAssertEqual(WidgetFixtures.chatEntry(date: now).target?.identity?.name, "Atum")
        XCTAssertNil(WidgetFixtures.chatEntry(family: .accessoryCircular, date: now, isPlaceholder: true).target?.identity,
                     "accessory placeholders carry no identity")
    }

    func testChatProviderPlaceholderAndGalleryFollowTheFamily() {
        let reader = FixtureSnapshotReader(WidgetFixtures.read(.normal, now: now))
        let provider = ChatTimelineProvider(makeReader: { reader }, now: { [now] in now })
        let accessory = provider.entries(family: .accessoryCircular, configured: nil, isPreview: true)[0]
        XCTAssertNotNil(accessory.target, "the gallery still targets the Atum chat")
        XCTAssertNil(accessory.target?.identity, "accessory gallery carries no identity")
        XCTAssertEqual(reader.identityRequests, [])
    }

    func testCompanyOnlyUnreadsWithNoHomeRowsAreReadyWithTheAuthoritativeTotal() {
        let counts = WidgetFixtures.counts(total: 5, chats: [])
        let content = WidgetCountsContent(counts, now: now)
        XCTAssertEqual(content.status, .ready)
        XCTAssertEqual(content.total, 5)
        XCTAssertEqual(WidgetCountsContent(WidgetFixtures.counts(total: 0, chats: []), now: now).status, .empty)
    }

    // MARK: Selection and faces

    func testSmallSelectsTheFirstThreeUnreadChatsOrTheFirstThree() {
        let read = WidgetFixtures.read(.normal, now: now)!
        let small = WidgetTimelineBuilder.chatsSelection(read.identity!.chats, marks: read.counts.marks, family: .systemSmall)
        XCTAssertEqual(small.map(\.name), ["Lan", "Minh", "Team"], "quiet dot counts as a mark")
        let caughtUp = WidgetFixtures.read(.caughtUp, now: now)!
        XCTAssertEqual(WidgetTimelineBuilder.chatsSelection(caughtUp.identity!.chats, marks: caughtUp.counts.marks,
                                                            family: .systemSmall).map(\.name), ["Atum", "Lan", "Minh"])
    }

    func testMediumAndLargeKeepHomeOrder() {
        let chats = WidgetFixtures.manyChats(24)
        let counts = WidgetFixtures.counts(total: 12, chats: chats)
        let identity = WidgetFixtures.identity(chats: chats)
        XCTAssertEqual(WidgetTimelineBuilder.chatsSelection(identity.chats, marks: counts.marks, family: .systemMedium)
            .map(\.name), (0..<4).map { "Chat \($0)" })
        XCTAssertEqual(WidgetTimelineBuilder.chatsSelection(identity.chats, marks: counts.marks, family: .systemLarge)
            .map(\.name), (0..<6).map { "Chat \($0)" })
    }

    func testAtMostSixDownsampledFacesPerTimeline() {
        let chats = WidgetFixtures.manyChats(24)
        let read: WidgetSnapshot.Read = (WidgetFixtures.counts(total: 12, chats: chats),
                                         WidgetFixtures.identityWithFaces(chats))
        for family in systemFamilies {
            let faces = CountingFaceLoader()
            let entries = WidgetTimelineBuilder.chatsEntries(read: read, family: family, now: now, loadFace: faces.loader)
            XCTAssertLessThanOrEqual(faces.requests.count, WidgetTimelineBuilder.faceBudget, "\(family)")
            XCTAssertEqual(faces.requests.count, entries[0].roster?.count, "faces decoded once, shared by entries")
            let pixels = WidgetTimelineBuilder.facePixels(points: WidgetTimelineBuilder.facePointSize(chats: family))
            XCTAssertTrue(faces.requests.allSatisfy { $0.pixels == pixels && $0.pixels <= 168 }, "\(family)")
        }
        let faces = CountingFaceLoader()
        _ = WidgetTimelineBuilder.chatsEntries(read: read, family: .accessoryRectangular, now: now, loadFace: faces.loader)
        XCTAssertTrue(faces.requests.isEmpty, "accessories never decode faces")
    }

    func testIdentityFromAnotherGenerationIsIgnored() {
        let chats = WidgetFixtures.galleryChats
        let read: WidgetSnapshot.Read = (WidgetFixtures.counts(total: 3, chats: chats),
                                         WidgetFixtures.identity(chats: chats, generation: WidgetFixtures.otherGeneration))
        let entry = WidgetTimelineBuilder.chatsEntries(read: read, family: .systemMedium, now: now) { _, _, _ in nil }[0]
        XCTAssertNil(entry.roster)
    }

    // MARK: Chat widget resolution

    func testChatWidgetResolvesConfiguredThenAtumThenFirst() {
        let read = WidgetFixtures.read(.normal, now: now)!
        let lan = ChatEntity(id: WidgetFixtures.lanChat.key(), generation: WidgetFixtures.generation, name: "Lan")
        XCTAssertEqual(WidgetTimelineBuilder.chatTargetKey(configured: lan, counts: read.counts, identity: read.identity),
                       WidgetFixtures.lanChat.key())
        XCTAssertEqual(WidgetTimelineBuilder.chatTargetKey(configured: nil, counts: read.counts, identity: read.identity),
                       WidgetFixtures.atumChat.key())
        XCTAssertEqual(WidgetTimelineBuilder.chatTargetKey(configured: nil, counts: read.counts, identity: nil),
                       WidgetFixtures.atumChat.key(), "locked: the counts' Atum key")
        let noAtum = [WidgetFixtures.lanChat, WidgetFixtures.minhChat]
        XCTAssertEqual(WidgetTimelineBuilder.chatTargetKey(
            configured: nil, counts: WidgetFixtures.counts(total: 3, chats: noAtum, atum: false),
            identity: WidgetFixtures.identity(chats: noAtum)), WidgetFixtures.lanChat.key())
    }

    func testChatWidgetTreatsOtherGenerationsUnknownKeysAndNoChatsAsMissing() {
        let read = WidgetFixtures.read(.normal, now: now)!
        let stale = ChatEntity(id: WidgetFixtures.lanChat.key(), generation: WidgetFixtures.otherGeneration, name: "Lan")
        XCTAssertNil(WidgetTimelineBuilder.chatTargetKey(configured: stale, counts: read.counts, identity: read.identity))
        let unknown = ChatEntity(id: WidgetFixtures.lanChat.key(generation: WidgetFixtures.otherGeneration),
                                 generation: WidgetFixtures.generation, name: "Lan")
        XCTAssertNil(WidgetTimelineBuilder.chatTargetKey(configured: unknown, counts: read.counts, identity: read.identity))
        for scenario: WidgetFixtures.Scenario in [.empty, .signedOut] {
            let entry = WidgetTimelineBuilder.chatEntries(read: WidgetFixtures.read(scenario, now: now), family: .systemSmall,
                                                          configured: nil, now: now) { _, _, _ in nil }[0]
            XCTAssertNil(entry.target, "\(scenario)")
        }
    }

    func testChatTargetCarriesTheMarkFromCounts() {
        let minh = ChatEntity(id: WidgetFixtures.minhChat.key(), generation: WidgetFixtures.generation, name: "Minh")
        let entry = WidgetTimelineBuilder.chatEntries(read: WidgetFixtures.read(.locked, now: now), family: .systemSmall,
                                                      configured: minh, now: now) { _, _, _ in nil }[0]
        XCTAssertEqual(entry.target?.mark, .mention(1))
        XCTAssertNil(entry.target?.identity, "locked: no identity")
    }
}
