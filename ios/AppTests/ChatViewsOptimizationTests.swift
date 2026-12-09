@testable import AtumMobile
import AtumChat
import AtumNativeAPI
import SwiftUI
import UIKit
import XCTest

@MainActor
final class ChatViewsOptimizationTests: XCTestCase {
    func testReadingAnchorTracksScrollAndInvalidatesEarlierMeasurements() {
        var positions = TranscriptRowPositions()
        let marker = DisplayIdentityTable.readMarkerID
        positions.order = ["first", marker, "tall", "unmeasured", "last"]
        positions.minY = ["first": 0, marker: 320, "tall": 100, "last": 500]
        func row(at top: Double) -> TranscriptAnchor? {
            positions.readingAnchor(.init(distanceFromBottom: 0, distanceFromTop: top, viewportHeight: 80,
                                          contentHeight: 600, offsetY: top - 12, insetTop: 12))
        }
        XCTAssertEqual(row(at: 315)?.id, "tall")
        XCTAssertEqual(row(at: 500.5)?.viewportY, -0.5)
        XCTAssertEqual(row(at: 10)?.id, "first")
        XCTAssertEqual(row(at: 499)?.id, "last")
        positions.minY["unmeasured"] = 490
        XCTAssertEqual(row(at: 485)?.id, "unmeasured")
        positions.minY["first"] = 495 // Earlier in display order, even during out-of-order layout.
        XCTAssertEqual(row(at: 490)?.id, "first")
        positions.order = ["last", "first"]
        XCTAssertEqual(row(at: 490)?.id, "last")
        positions.order.removeAll()
        XCTAssertNil(row(at: 490))
    }

    func testReadingAnchorIgnoresNonFiniteGeometryAndNonFiniteRowPositions() {
        var positions = TranscriptRowPositions()
        positions.order = ["bad", "first", "second"]
        positions.minY = ["bad": .nan, "first": 100, "second": 300]

        let valid = TranscriptGeometry(distanceFromBottom: 0, distanceFromTop: 120, viewportHeight: 80,
                                       contentHeight: 500, offsetY: 108, insetTop: 12)
        XCTAssertEqual(positions.readingAnchor(valid)?.id, "first")
        XCTAssertTrue(positions.hasAnchorPrefix)

        let badGeometries: [TranscriptGeometry] = [
            .init(distanceFromBottom: 0, distanceFromTop: 120, viewportHeight: .nan,
                  contentHeight: 500, offsetY: 108, insetTop: 12),
            .init(distanceFromBottom: 0, distanceFromTop: 120, viewportHeight: .infinity,
                  contentHeight: 500, offsetY: 108, insetTop: 12),
            .init(distanceFromBottom: 0, distanceFromTop: 120, viewportHeight: -.infinity,
                  contentHeight: 500, offsetY: 108, insetTop: 12),
            .init(distanceFromBottom: 0, distanceFromTop: 120, viewportHeight: 80,
                  contentHeight: 500, offsetY: .nan, insetTop: 12),
            .init(distanceFromBottom: 0, distanceFromTop: 120, viewportHeight: 80,
                  contentHeight: 500, offsetY: 108, insetTop: .infinity),
        ]
        for bad in badGeometries {
            XCTAssertNil(positions.readingAnchor(bad))
        }
        // Prefix remains intact and subsequent valid queries still resolve cleanly.
        XCTAssertTrue(positions.hasAnchorPrefix)
        XCTAssertEqual(positions.readingAnchor(valid)?.id, "first")
    }

    func testUpdateMinYPreservesAnchorPrefixWhenUnchangedAndInvalidatesWhenChanged() {
        var positions = TranscriptRowPositions()
        positions.order = ["first", "second", "third"]
        positions.minY = ["first": 0, "second": 200, "third": 400]

        let geometry = TranscriptGeometry(distanceFromBottom: 0, distanceFromTop: 210, viewportHeight: 80,
                                          contentHeight: 600, offsetY: 198, insetTop: 12)
        XCTAssertEqual(positions.readingAnchor(geometry)?.id, "second")
        XCTAssertTrue(positions.hasAnchorPrefix)

        // Writing an identical minY must not reset the cached scroll-anchor prefix.
        positions.updateMinY(200, for: "second")
        XCTAssertTrue(positions.hasAnchorPrefix)
        XCTAssertEqual(positions.readingAnchor(geometry)?.id, "second")

        // Writing a changed minY invalidates the prefix and updates anchor selection.
        positions.updateMinY(215, for: "first")
        XCTAssertFalse(positions.hasAnchorPrefix)
        XCTAssertEqual(positions.readingAnchor(geometry)?.id, "first")
        XCTAssertTrue(positions.hasAnchorPrefix)

        // Recording a newly measured row invalidates the prefix.
        positions.updateMinY(0, for: "first")
        positions.order = ["first", "second", "fourth", "third"]
        XCTAssertEqual(positions.readingAnchor(geometry)?.id, "second")
        XCTAssertTrue(positions.hasAnchorPrefix)
        positions.updateMinY(212, for: "fourth")
        XCTAssertFalse(positions.hasAnchorPrefix)
        XCTAssertEqual(positions.readingAnchor(geometry)?.id, "fourth")
    }

    func testMessageFoldMeasureUncacheableCallDoesNotPoisonSubsequentCachedResult() {
        let id = "b5-uncacheable-\(UUID().uuidString)"
        let body = (1...25).map { "Long paragraph \($0) for fold threshold." }.joined(separator: "\n\n")
        let shortBlocks = MarkdownBlocks.blocks(MessageMarkup.parse("Short"))
        let longBlocks = MarkdownBlocks.blocks(MessageMarkup.parse(body))
        XCTAssertEqual(longBlocks.count, 25)

        // Transient uncacheable estimate (e.g. handover fallback) must not cache under `id`.
        XCTAssertFalse(MessageFoldMeasure.isLong(id: id, body: body, blocks: shortBlocks,
                                                 isOwn: false, gutter: 0, flat: false,
                                                 size: .large, cacheable: false))
        XCTAssertTrue(MessageFoldMeasure.isLong(id: id, body: body, blocks: longBlocks,
                                                isOwn: false, gutter: 0, flat: false,
                                                size: .large, cacheable: true))

        // Reverse direction: a long uncacheable fallback must not shadow a short cached result.
        let reverseID = "b5-uncacheable-reverse-\(UUID().uuidString)"
        XCTAssertTrue(MessageFoldMeasure.isLong(id: reverseID, body: body, blocks: longBlocks,
                                                isOwn: false, gutter: 0, flat: false,
                                                size: .large, cacheable: false))
        XCTAssertFalse(MessageFoldMeasure.isLong(id: reverseID, body: body, blocks: shortBlocks,
                                                 isOwn: false, gutter: 0, flat: false,
                                                 size: .large, cacheable: true))
    }

    func testMessageFoldMeasurePrivateCosHandoverRefreshesWhenParsedBodyArrives() throws {
        let sender = "@private-cos:atum.example"
        let boardURL = "https://atumplatform.com/#atum-board/11111111-1111-1111-1111-111111111111/22222222-2222-2222-2222-222222222222"
        let title = "Open company board"
        let lines = (1...25).map { "Line \($0)" }.joined(separator: "\n\n")
        let body = "\(PrivateCosGreeting.agentLabel) welcome.\n\n\(lines)\n\n\(title): \(boardURL)"
        let formatted = "<a href=\"https://matrix.to/#/\(sender)\">\(PrivateCosGreeting.agentLabel)</a> welcome.<br><br><a href=\"\(boardURL)\">\(title)</a>"
        let greeting = try XCTUnwrap(PrivateCosGreeting.parse(sender: sender, body: body,
                                                              format: "org.matrix.custom.html",
                                                              formattedBody: formatted))
        let id = "b5-handover-\(UUID().uuidString)"
        let item = ChatItem(id: id, kind: .message, sender: sender, body: body, privateCosGreeting: greeting)
        XCTAssertNotEqual(item.markdownBody, item.body)

        let shortParsed = MessageMarkup.parse("Short projected body")
        let shortBlocks = MarkdownBlocks.blocks(shortParsed)
        let longBlocks = MarkdownBlocks.blocks(MessageMarkup.parse(body))
        XCTAssertGreaterThan(longBlocks.count, MessageFold.foldsAfterLines)

        // Pass 1 (handover, parsedBody == nil): measures raw `body` without caching or evaluating `blocks`.
        var blocksEvaluated = false
        func load(_ blocks: [MarkdownBlocks.Block]) -> [MarkdownBlocks.Block] {
            blocksEvaluated = true
            return blocks
        }
        let beforeParsed = MessageFoldMeasure.isLong(
            item: item, id: id, parsedBody: nil,
            blocks: load(shortBlocks),
            gutter: 0, flat: false, size: .large
        )
        XCTAssertTrue(beforeParsed)
        XCTAssertFalse(blocksEvaluated)

        // Pass 2 (parsedBody arrives): recomputes from `blocks` and caches under `markdownBody`.
        blocksEvaluated = false
        let afterParsed = MessageFoldMeasure.isLong(
            item: item, id: id, parsedBody: shortParsed,
            blocks: load(shortBlocks),
            gutter: 0, flat: false, size: .large
        )
        XCTAssertFalse(afterParsed)
        XCTAssertTrue(blocksEvaluated)

        // Pass 3 (subsequent render): hits the cache without re-evaluating `blocks`.
        blocksEvaluated = false
        let cached = MessageFoldMeasure.isLong(
            item: item, id: id, parsedBody: shortParsed,
            blocks: load(longBlocks),
            gutter: 0, flat: false, size: .large
        )
        XCTAssertFalse(cached)
        XCTAssertFalse(blocksEvaluated)
    }

    func testMessageFoldMeasurePrivateCosHandoverParsesAndCachesProjectedMarkdownBody() throws {
        let sender = "@private-cos:atum.example"
        let boardURL = "https://atumplatform.com/#atum-board/11111111-1111-1111-1111-111111111111/22222222-2222-2222-2222-222222222222"
        let title = "Open company board"
        let lines = (1...25).map { "Line \($0)" }.joined(separator: "\n\n")
        let body = "\(PrivateCosGreeting.agentLabel) welcome.\n\n\(lines)\n\n\(title): \(boardURL)"
        let formatted = "<a href=\"https://matrix.to/#/\(sender)\">\(PrivateCosGreeting.agentLabel)</a> welcome.<br><br><a href=\"\(boardURL)\">\(title)</a>"
        let greeting = try XCTUnwrap(PrivateCosGreeting.parse(sender: sender, body: body,
                                                              format: "org.matrix.custom.html",
                                                              formattedBody: formatted))
        let id = "b5-handover-projected-\(UUID().uuidString)"
        let item = ChatItem(id: id, kind: .message, sender: sender, body: body, privateCosGreeting: greeting)
        XCTAssertNotEqual(item.markdownBody, item.body)

        let parsedProjected = MessageMarkup.parse(item.markdownBody)
        let projectedBlocks = MarkdownBlocks.blocks(parsedProjected)
        let shortBlocks = MarkdownBlocks.blocks(MessageMarkup.parse("Short"))
        XCTAssertGreaterThan(projectedBlocks.count, MessageFold.foldsAfterLines)
        XCTAssertFalse(projectedBlocks.contains { String($0.text.characters).contains(boardURL) })
        XCTAssertTrue(projectedBlocks.contains { String($0.text.characters).contains(title) })

        var blocksEvaluated = false
        func load(_ blocks: [MarkdownBlocks.Block]) -> [MarkdownBlocks.Block] {
            blocksEvaluated = true
            return blocks
        }

        // Pass 1 (handover, parsedBody == nil): measures raw `body` without caching or evaluating `blocks`.
        let beforeParsed = MessageFoldMeasure.isLong(
            item: item, id: id, parsedBody: nil,
            blocks: load(shortBlocks),
            gutter: 0, flat: false, size: .large
        )
        XCTAssertTrue(beforeParsed)
        XCTAssertFalse(blocksEvaluated)

        // Pass 2 (parsedBody for `item.markdownBody` arrives): evaluates `projectedBlocks` and caches under `markdownBody`.
        blocksEvaluated = false
        let afterParsed = MessageFoldMeasure.isLong(
            item: item, id: id, parsedBody: parsedProjected,
            blocks: load(projectedBlocks),
            gutter: 0, flat: false, size: .large
        )
        XCTAssertTrue(afterParsed)
        XCTAssertTrue(blocksEvaluated)

        // Pass 3 (subsequent render): hits the cache populated by Pass 2 without re-evaluating `blocks`.
        blocksEvaluated = false
        let cached = MessageFoldMeasure.isLong(
            item: item, id: id, parsedBody: parsedProjected,
            blocks: load(shortBlocks),
            gutter: 0, flat: false, size: .large
        )
        XCTAssertTrue(cached)
        XCTAssertFalse(blocksEvaluated)
    }

    func testNativeRichTextEndsInTextUsesSharedMarkdownBlocks() {
        let paragraphBlocks = MarkdownBlocks.blocks(MessageMarkup.parse("Hello world"))
        XCTAssertTrue(NativeRichText.endsInText(paragraphBlocks))

        let codeBlocks = MarkdownBlocks.blocks(MessageMarkup.parse("```swift\nlet x = 1\n```"))
        XCTAssertFalse(NativeRichText.endsInText(codeBlocks))
    }

    // MARK: S2a root quick wins: the tab bar

    /// The hero medallion is drawn once per (side, dark, solid, scale); a hit
    /// returns the same instance and does not even load the mark.
    func testVoiceHeroMedallionIsDrawnOncePerAppearance() throws {
        let mark = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { _ in }
        var loads = 0
        func medallion(side: CGFloat, dark: Bool = false, solid: Bool = false, scale: CGFloat = 2) -> UIImage? {
            AtumBrandTile.cachedHeroMedallion(side: side, dark: dark, solid: solid, scale: scale,
                                              markImage: { loads += 1; return mark }())
        }
        // Sides the bar never draws (whole pixels at 2x), so this test owns
        // its cache keys.
        let side: CGFloat = 41.5
        let first = try XCTUnwrap(medallion(side: side))
        XCTAssertEqual(first.size, CGSize(width: side, height: side))
        XCTAssertEqual(first.scale, 2)
        XCTAssertEqual(first.renderingMode, .alwaysOriginal)
        XCTAssertTrue(medallion(side: side) === first)
        XCTAssertEqual(loads, 1, "a hit neither loads the mark nor draws")

        let variants = [medallion(side: side, dark: true), medallion(side: side, solid: true),
                        medallion(side: side, scale: 3), medallion(side: side + 1)]
        for variant in variants {
            XCTAssertNotNil(variant)
            XCTAssertFalse(variant === first, "each key part draws its own medallion")
        }
        XCTAssertEqual(loads, 5)
        XCTAssertTrue(medallion(side: side) === first)
        XCTAssertTrue(medallion(side: side, dark: true) === variants[0])
        XCTAssertEqual(loads, 5)

        // A missing mark is not remembered: the next pass draws.
        XCTAssertNil(AtumBrandTile.cachedHeroMedallion(side: 93.5, dark: false, solid: false, scale: 2,
                                                       markImage: nil))
        XCTAssertNotNil(AtumBrandTile.cachedHeroMedallion(side: 93.5, dark: false, solid: false, scale: 2,
                                                          markImage: mark))
        // The shipped mark, as `RootTabs` asks for it.
        let shipped = try XCTUnwrap(AtumBrandTile.cachedHeroMedallion(side: 36, dark: true, solid: false, scale: 3))
        XCTAssertTrue(AtumBrandTile.cachedHeroMedallion(side: 36, dark: true, solid: false, scale: 3) === shipped)
    }

    /// A tab glyph is configured once per (name, size), so a shell pass hands
    /// the bar the image it already has.
    func testTabIconsAreConfiguredOncePerNameAndSize() throws {
        var loads = 0
        let load: (String) -> UIImage? = { name in
            loads += 1
            return UIImage(systemName: name)
        }
        let size: CGFloat = 24.125
        let first = try XCTUnwrap(RootTabIcons.image(named: "folder", pointSize: size, load: load))
        XCTAssertTrue(RootTabIcons.image(named: "folder", pointSize: size, load: load) === first)
        XCTAssertEqual(loads, 1, "a hit does not load or configure the symbol again")

        let otherName = try XCTUnwrap(RootTabIcons.image(named: "folder.fill", pointSize: size, load: load))
        let otherSize = try XCTUnwrap(RootTabIcons.image(named: "folder", pointSize: size + 1, load: load))
        XCTAssertFalse(otherName === first)
        XCTAssertFalse(otherSize === first)
        XCTAssertTrue(RootTabIcons.image(named: "folder.fill", pointSize: size, load: load) === otherName)
        XCTAssertEqual(loads, 3)

        // A missing asset is not remembered.
        XCTAssertNil(RootTabIcons.image(named: "s2a.absent", pointSize: size) { _ in nil })
        XCTAssertNotNil(RootTabIcons.image(named: "s2a.absent", pointSize: size) { _ in UIImage(systemName: "folder") })
    }

    /// A shell pass with the same slots, hero, bar visibility and selected
    /// tab schedules no bar work; any one of them changing does.
    func testTabBarBridgeSchedulesWorkOnlyWhenItsInputsChange() {
        let controller = TabBarItemIdentifiers.Controller()
        var inputs = TabBarItemIdentifiers.Inputs(
            identifiers: ["phone.tab.chats", "phone.tab.voiceCapture", "phone.tab.store"],
            voiceHeroIndex: 1, hidesTabBar: false, selectedTab: .home)
        XCTAssertTrue(controller.receive(inputs), "the first pass applies")
        XCTAssertFalse(controller.receive(inputs), "an unchanged pass schedules nothing")

        inputs.hidesTabBar = true
        XCTAssertTrue(controller.receive(inputs))
        inputs.selectedTab = .store
        XCTAssertTrue(controller.receive(inputs))
        inputs.voiceHeroIndex = nil
        XCTAssertTrue(controller.receive(inputs))
        inputs.identifiers.removeLast()
        XCTAssertTrue(controller.receive(inputs))
        XCTAssertFalse(controller.receive(inputs))
        XCTAssertEqual(controller.inputs, inputs)

        // Outside a tab bar there is nothing to settle, and nothing crashes.
        XCTAssertFalse(controller.needsApply)
        controller.loadViewIfNeeded()
        controller.apply()
        controller.viewDidLayoutSubviews()
        controller.refreshVoiceHeroAction()
    }
}
