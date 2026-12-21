import AtumExtensionCore
import SwiftUI
import WidgetKit
import XCTest

/// widgets.md §2.4–§2.7 and §3.1: the layout each family draws for each state, StandBy and
/// the `.privacy` placeholder rendering identity-free, accessories taking counts only.
@MainActor
final class WidgetLayoutTests: XCTestCase {
    private let now = WidgetFixtures.referenceDate
    private let allFamilies: [WidgetFamily] = [.systemSmall, .systemMedium, .systemLarge,
                                               .accessoryInline, .accessoryCircular, .accessoryRectangular]

    private func chatsEntry(_ scenario: WidgetFixtures.Scenario, _ family: WidgetFamily) -> ChatsEntry {
        let reader = FixtureSnapshotReader(WidgetFixtures.read(scenario, now: now))
        return ChatsTimelineProvider(makeReader: { reader }, now: { [now] in now }).entries(family: family, isPreview: false)[0]
    }

    private func layout(_ scenario: WidgetFixtures.Scenario, _ family: WidgetFamily, background: Bool = true,
                        redaction: RedactionReasons = [], typeSize: DynamicTypeSize = .large) -> ChatsLayout {
        ChatsLayout.resolve(family: family, showsContainerBackground: background, redactionReasons: redaction,
                            dynamicTypeSize: typeSize, entry: chatsEntry(scenario, family))
    }

    // MARK: Chats

    func testNormalHomeScreenLayoutsShowIdentity() {
        guard case let .small(counts, faces) = layout(.normal, .systemSmall) else { return XCTFail("small") }
        XCTAssertEqual(counts.total, 3)
        XCTAssertEqual(faces.map(\.name), ["Lan", "Minh", "Team"])
        guard case let .medium(_, tiles, slots) = layout(.normal, .systemMedium) else { return XCTFail("medium") }
        XCTAssertEqual(tiles.map(\.name), ["Atum", "Lan", "Minh", "Team"])
        XCTAssertEqual(slots, 4)
        guard case let .large(_, rows) = layout(.normal, .systemLarge) else { return XCTFail("large") }
        XCTAssertEqual(rows.map(\.name), ["Atum", "Lan", "Minh", "Team"])
    }

    func testCompanyOnlyUnreadsShowTheCountNotCaughtUpOrEmptyTiles() {
        let read: WidgetSnapshot.Read = (WidgetFixtures.counts(total: 5, chats: [], observedAt: now),
                                         WidgetFixtures.identity(chats: []))
        let styles: [(WidgetFamily, ChatsLayout.CountsStyle)] = [(.systemSmall, .small), (.systemMedium, .medium),
                                                                 (.systemLarge, .large)]
        for (family, style) in styles {
            let entry = WidgetTimelineBuilder.chatsEntries(read: read, family: family, now: now) { _, _, _ in nil }[0]
            XCTAssertEqual(entry.roster, [])
            let layout = ChatsLayout.resolve(family: family, showsContainerBackground: true, redactionReasons: [],
                                             dynamicTypeSize: .large, entry: entry)
            XCTAssertEqual(layout, .counts(entry.counts, style), "\(family)")
            XCTAssertEqual(entry.counts.total, 5)
        }
        let inline = WidgetTimelineBuilder.chatsEntries(read: read, family: .accessoryInline, now: now) { _, _, _ in nil }[0]
        XCTAssertEqual(inline.counts.status, .ready)
    }

    func testAccentedRenderingUsesPrimaryForTextOnly() {
        XCTAssertTrue(WidgetRenderingMode.accented.usesPrimaryContent, "tinted and clear Liquid Glass")
        XCTAssertFalse(WidgetRenderingMode.fullColor.usesPrimaryContent)
        XCTAssertFalse(WidgetRenderingMode.vibrant.usesPrimaryContent, "accessories never draw pills or names")
    }

    func testFewerThanFourChatsKeepFourSlots() {
        guard case let .medium(_, tiles, slots) = layout(.capped, .systemMedium) else { return XCTFail("medium") }
        XCTAssertEqual(tiles.count, 2)
        XCTAssertEqual(slots, 4)
    }

    func testAccessibilitySizesShowThreeTilesAndFourRows() {
        let chats = WidgetFixtures.manyChats(8)
        let read: WidgetSnapshot.Read = (WidgetFixtures.counts(total: 4, chats: chats), WidgetFixtures.identity(chats: chats))
        for family: WidgetFamily in [.systemMedium, .systemLarge] {
            let entry = WidgetTimelineBuilder.chatsEntries(read: read, family: family, now: now) { _, _, _ in nil }[0]
            let layout = ChatsLayout.resolve(family: family, showsContainerBackground: true, redactionReasons: [],
                                             dynamicTypeSize: .accessibility1, entry: entry)
            switch layout {
            case let .medium(_, tiles, slots): XCTAssertEqual([tiles.count, slots], [3, 3])
            case let .large(_, rows): XCTAssertEqual(rows.count, 4)
            default: XCTFail("\(family)")
            }
        }
    }

    func testStandByNeverDrawsIdentity() {
        for scenario: WidgetFixtures.Scenario in [.normal, .mentions, .longName, .stale, .caughtUp] {
            for family: WidgetFamily in [.systemSmall, .systemMedium, .systemLarge] {
                let layout = layout(scenario, family, background: false)
                XCTAssertEqual(layout, .counts(chatsEntry(scenario, family).counts, .small), "\(scenario) \(family)")
                XCTAssertFalse(layout.showsIdentity)
            }
        }
    }

    func testPrivacyRedactionRendersTheIdentityFreeLayout() {
        XCTAssertFalse(WidgetPrivacy.showsIdentity(redactionReasons: .privacy))
        XCTAssertFalse(WidgetPrivacy.showsIdentity(redactionReasons: [.privacy, .placeholder]))
        XCTAssertTrue(WidgetPrivacy.showsIdentity(redactionReasons: []))
        XCTAssertTrue(WidgetPrivacy.showsIdentity(redactionReasons: .placeholder))
        let styles: [WidgetFamily: ChatsLayout.CountsStyle] = [.systemSmall: .small, .systemMedium: .medium, .systemLarge: .large]
        for (family, style) in styles {
            let redacted = layout(.normal, family, redaction: .privacy)
            XCTAssertEqual(redacted, .counts(chatsEntry(.normal, family).counts, style), "\(family)")
            XCTAssertTrue(layout(.normal, family).showsIdentity, "unredacted branch shows identity: \(family)")
        }
    }

    func testLockedTimelineRendersIdentityFree() {
        let styles: [WidgetFamily: ChatsLayout.CountsStyle] = [.systemSmall: .small, .systemMedium: .medium, .systemLarge: .large]
        for (family, style) in styles {
            XCTAssertEqual(layout(.locked, family), .counts(chatsEntry(.locked, family).counts, style), "\(family)")
        }
    }

    func testAccessoriesAreCountsOnlyInEveryState() {
        for scenario in WidgetFixtures.Scenario.allCases {
            for family: WidgetFamily in [.accessoryInline, .accessoryCircular, .accessoryRectangular] {
                let entry = chatsEntry(scenario, family)
                XCTAssertNil(entry.roster, "\(scenario) \(family)")
                let layout = layout(scenario, family)
                XCTAssertFalse(layout.showsIdentity)
                switch (family, layout) {
                case (.accessoryInline, .accessoryInline(entry.counts)),
                     (.accessoryCircular, .accessoryCircular(entry.counts)),
                     (.accessoryRectangular, .accessoryRectangular(entry.counts)): break
                default: XCTFail("\(scenario) \(family): \(layout)")
                }
            }
        }
    }

    func testIdentityFreeViewsTakeOnlyCountsContent() {
        // Compile-time contract: these initialisers accept nothing that could carry identity.
        let accessoryInline: (WidgetCountsContent) -> ChatsAccessoryInlineView = ChatsAccessoryInlineView.init(counts:)
        let accessoryCircular: (WidgetCountsContent) -> ChatsAccessoryCircularView = ChatsAccessoryCircularView.init(counts:)
        let accessoryRectangular: (WidgetCountsContent) -> ChatsAccessoryRectangularView =
            ChatsAccessoryRectangularView.init(counts:)
        let standBy: (WidgetCountsContent, ChatsLayout.CountsStyle, Date) -> ChatsCountsView = ChatsCountsView.init
        let chatGlyph: (ChatGlyphContent) -> ChatGlyphView = ChatGlyphView.init(content:)
        _ = (accessoryInline, accessoryCircular, accessoryRectangular, standBy, chatGlyph)

        let identityLabels = ["name", "face", "roomID", "monogram", "roster", "identity", "preview"]
        for value in [Mirror(reflecting: WidgetCountsContent.signedOut),
                      Mirror(reflecting: ChatGlyphContent(roomKey: WidgetFixtures.atumChat.key(), mark: .dot, isOld: false))] {
            let labels = value.children.compactMap(\.label)
            XCTAssertTrue(labels.allSatisfy { label in !identityLabels.contains(where: label.contains) }, "\(labels)")
        }
    }

    func testNoPreviewTextAnywhere() {
        let mirrors = [Mirror(reflecting: WidgetRosterChat(id: "k", kind: .person, name: "n", mark: .none)),
                       Mirror(reflecting: chatsEntry(.normal, .systemLarge)),
                       Mirror(reflecting: WidgetFixtures.identity(chats: [WidgetFixtures.lanChat]).chats[0])]
        for mirror in mirrors {
            XCTAssertFalse(mirror.children.contains { $0.label?.localizedCaseInsensitiveContains("preview") == true })
        }
    }

    func testSignedOutAndEmptyStatesForSystemFamilies() {
        for family: WidgetFamily in [.systemSmall, .systemMedium, .systemLarge] {
            XCTAssertEqual(layout(.signedOut, family), .signedOut)
            XCTAssertEqual(layout(.empty, family), .empty(chatsEntry(.empty, family).counts))
        }
    }

    func testOldDataKeepsDataAndFlagsIt() {
        guard case let .large(counts, rows) = layout(.stale, .systemLarge) else { return XCTFail("large") }
        XCTAssertTrue(counts.isOld)
        XCTAssertEqual(rows.count, 4)
    }

    // MARK: Chat

    private func chatLayout(_ scenario: WidgetFixtures.Scenario, _ family: WidgetFamily, configured: ChatEntity? = nil,
                            background: Bool = true, redaction: RedactionReasons = []) -> ChatLayout {
        let reader = FixtureSnapshotReader(WidgetFixtures.read(scenario, now: now))
        let entry = ChatTimelineProvider(makeReader: { reader }, now: { [now] in now })
            .entries(family: family, configured: configured, isPreview: false)[0]
        return ChatLayout.resolve(family: family, showsContainerBackground: background, redactionReasons: redaction,
                                  entry: entry)
    }

    func testChatWidgetLayouts() {
        guard case let .face(content, chat) = chatLayout(.normal, .systemSmall) else { return XCTFail("face") }
        XCTAssertEqual(chat.name, "Atum")
        XCTAssertEqual(content.route, .chat(roomKey: WidgetFixtures.atumChat.key()))
        let atum = ChatGlyphContent(roomKey: WidgetFixtures.atumChat.key(), mark: .none, isOld: false)
        XCTAssertEqual(chatLayout(.normal, .systemSmall, background: false), .glyph(atum, accessory: false), "StandBy")
        XCTAssertEqual(chatLayout(.normal, .systemSmall, redaction: .privacy), .glyph(atum, accessory: false), "privacy")
        XCTAssertEqual(chatLayout(.locked, .systemSmall), .glyph(atum, accessory: false), "locked")
        XCTAssertEqual(chatLayout(.normal, .accessoryCircular), .glyph(atum, accessory: true))
        XCTAssertEqual(chatLayout(.signedOut, .systemSmall), .signedOut(accessory: false))
        XCTAssertEqual(chatLayout(.signedOut, .accessoryCircular), .signedOut(accessory: true))
        XCTAssertEqual(chatLayout(.empty, .systemSmall), .missing(accessory: false))
        XCTAssertEqual(chatLayout(.empty, .accessoryCircular), .missing(accessory: true))
        XCTAssertEqual(chatLayout(.empty, .systemSmall).route, .home)
    }

    func testChatWidgetMissingChatRoutesHome() {
        let stale = ChatEntity(id: WidgetFixtures.lanChat.key(), generation: WidgetFixtures.otherGeneration, name: "Lan")
        let layout = chatLayout(.normal, .systemSmall, configured: stale)
        XCTAssertEqual(layout, .missing(accessory: false))
        XCTAssertEqual(layout.route, .home)
    }

    func testChatWidgetOldMarkAndMentionGlyph() {
        let minh = ChatEntity(id: WidgetFixtures.minhChat.key(), generation: WidgetFixtures.generation, name: "Minh")
        guard case let .glyph(content, accessory) = chatLayout(.stale, .accessoryCircular, configured: minh) else {
            return XCTFail("glyph")
        }
        XCTAssertTrue(accessory)
        XCTAssertEqual(content.mark, .mention(1))
        XCTAssertTrue(content.isOld)
    }
}
