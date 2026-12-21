import AtumExtensionCore
import SwiftUI
import UIKit
import WidgetKit
import XCTest

/// widgets.md §4 F1 fit assertions: every family laid out through a `UIHostingController` at
/// both device classes, at `.large` and `.accessibility3`, in en and vi, with the long-name
/// fixture and a `99+` total. The count is never clipped; names stay within their line limits.
/// Rendered PNGs are attached as evidence only, never as pass criteria.
@MainActor
final class WidgetFitTests: XCTestCase {
    private struct DeviceClass {
        let name: String
        let small: CGSize
        let medium: CGSize
        let large: CGSize
    }

    private let devices = [
        DeviceClass(name: "6.1", small: CGSize(width: 158, height: 158), medium: CGSize(width: 338, height: 158),
                    large: CGSize(width: 338, height: 354)),
        DeviceClass(name: "6.3", small: CGSize(width: 170, height: 170), medium: CGSize(width: 364, height: 170),
                    large: CGSize(width: 364, height: 382)),
    ]
    private let typeSizes: [DynamicTypeSize] = [.large, .accessibility3]
    private let locales = [Locale(identifier: "en"), Locale(identifier: "vi")]
    /// WidgetKit's default content margin on iPhone.
    private let margin: CGFloat = 16
    private let now = WidgetFixtures.referenceDate

    private func size(_ family: WidgetFamily, _ device: DeviceClass) -> CGSize {
        switch family {
        case .systemMedium: device.medium
        case .systemLarge: device.large
        default: device.small
        }
    }

    private func fitting<V: View>(_ view: V, width: CGFloat? = nil, typeSize: DynamicTypeSize = .large) -> CGSize {
        let host = UIHostingController(rootView: view.environment(\.dynamicTypeSize, typeSize))
        return host.sizeThatFits(in: CGSize(width: width ?? .greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
    }

    func testCountIsNeverClipped() {
        for device in devices {
            let available = device.small.width - 2 * margin
            for typeSize in typeSizes {
                let natural = fitting(Text(verbatim: WidgetFormat.count(140)).font(WidgetType.count).lineLimit(1),
                                      typeSize: typeSize)
                XCTAssertLessThanOrEqual(natural.width * WidgetMetrics.countScale, available,
                                         "\(device.name) \(typeSize): 99+ fits after minimumScaleFactor")
            }
        }
        XCTAssertEqual(WidgetFormat.count(140), "99+")
    }

    func testNamesStayWithinTheirLineLimits() {
        let name = WidgetFixtures.longName.name
        for device in devices {
            let tileWidth = (device.medium.width - 2 * margin - 3 * WidgetMetrics.mediumTileSpacing) / 4
            for typeSize in typeSizes {
                let oneLine = fitting(Text(verbatim: name).font(WidgetType.tileName).lineLimit(1), typeSize: typeSize)
                let tile = fitting(Text(verbatim: name).font(WidgetType.tileName).lineLimit(1), width: tileWidth,
                                   typeSize: typeSize)
                XCTAssertEqual(tile.height, oneLine.height, accuracy: 0.5, "\(device.name) \(typeSize) medium")

                let nameLine = fitting(Text(verbatim: name).font(WidgetType.name).lineLimit(1), typeSize: typeSize)
                let chatName = fitting(Text(verbatim: name).font(WidgetType.name).lineLimit(2).multilineTextAlignment(.center),
                                       width: device.small.width - 2 * margin, typeSize: typeSize)
                XCTAssertLessThanOrEqual(chatName.height, nameLine.height * 2 + 2, "\(device.name) \(typeSize) chat small")
            }
        }
    }

    /// Every scenario's fresh (`now`) and, where the timeline has one, old (`observedAt + 6 h`)
    /// entry, resolved at `typeSize` so accessibility sizes get their 3-tile / 4-row layouts.
    private func layouts(for family: WidgetFamily, typeSize: DynamicTypeSize = .large) -> [(String, ChatsLayout)] {
        let scenarios: [WidgetFixtures.Scenario] = [.normal, .longName, .capped, .stale, .locked, .signedOut, .empty, .caughtUp]
        return scenarios.flatMap { scenario -> [(String, ChatsLayout)] in
            let entries = WidgetTimelineBuilder.chatsEntries(read: WidgetFixtures.read(scenario, now: now), family: family,
                                                             now: now) { _, _, _ in nil }
            return entries.flatMap { entry -> [(String, ChatsLayout)] in
                let freshness = entry.counts.isOld ? "old" : "fresh"
                return [true, false].map { background in
                    ("\(scenario)-\(freshness)-\(background ? "home" : "standby")",
                     ChatsLayout.resolve(family: family, showsContainerBackground: background, redactionReasons: [],
                                         dynamicTypeSize: typeSize, entry: entry))
                }
            }
        }
    }

    func testLayoutsCoverFreshAndOldEntriesAtEveryTypeSize() {
        for typeSize in typeSizes {
            let names = layouts(for: .systemMedium, typeSize: typeSize).map(\.0)
            XCTAssertTrue(names.contains("normal-fresh-home"), "\(typeSize)")
            XCTAssertTrue(names.contains("normal-old-home"), "\(typeSize)")
            XCTAssertTrue(names.contains("stale-old-home"), "\(typeSize)")
        }
        let accessibility = layouts(for: .systemMedium, typeSize: .accessibility3)
        guard case let .medium(_, _, slots)? = accessibility.first(where: { $0.0 == "longName-fresh-home" })?.1 else {
            return XCTFail("medium")
        }
        XCTAssertEqual(slots, 3)
    }

    func testEveryFamilyLaysOutAtBothDeviceClassesSizesAndLocales() {
        let families: [WidgetFamily] = [.systemSmall, .systemMedium, .systemLarge]
        for family in families {
            for device in devices {
                let frame = size(family, device)
                for typeSize in typeSizes {
                    for (name, layout) in layouts(for: family, typeSize: typeSize) {
                        for locale in locales {
                            let view = ChatsLayoutView(layout: layout, now: now)
                                .padding(margin)
                                .frame(width: frame.width, height: frame.height)
                                .environment(\.dynamicTypeSize, typeSize)
                                .environment(\.locale, locale)
                            let host = UIHostingController(rootView: view)
                            host.view.frame = CGRect(origin: .zero, size: frame)
                            host.view.layoutIfNeeded()
                            let fitted = host.sizeThatFits(in: frame)
                            XCTAssertLessThanOrEqual(fitted.width, frame.width + 0.5,
                                                     "\(family) \(device.name) \(name) \(typeSize) \(locale.identifier)")
                        }
                    }
                }
            }
        }
    }

    func testChatWidgetAndAccessoriesLayOut() {
        let target = ChatGlyphContent(roomKey: WidgetFixtures.longName.key(), mark: .count(140), isOld: true)
        let face = WidgetRosterChat(id: target.roomKey, kind: .group, name: WidgetFixtures.longName.name, mark: .count(140))
        let chatLayouts: [ChatLayout] = [.face(target, face), .glyph(target, accessory: false), .glyph(target, accessory: true),
                                         .missing(accessory: false), .missing(accessory: true),
                                         .signedOut(accessory: false), .signedOut(accessory: true)]
        let counts = WidgetCountsContent(status: .ready, total: 140, observedAt: now, isOld: true)
        let accessories: [ChatsLayout] = [.accessoryInline(counts), .accessoryCircular(counts), .accessoryRectangular(counts),
                                          .accessoryInline(.signedOut), .accessoryCircular(.signedOut),
                                          .accessoryRectangular(.signedOut)]
        for device in devices {
            for typeSize in typeSizes {
                for layout in chatLayouts {
                    let host = UIHostingController(rootView: ChatLayoutView(layout: layout).padding(margin)
                        .frame(width: device.small.width, height: device.small.height)
                        .environment(\.dynamicTypeSize, typeSize))
                    host.view.frame = CGRect(origin: .zero, size: device.small)
                    host.view.layoutIfNeeded()
                    XCTAssertLessThanOrEqual(host.sizeThatFits(in: device.small).width, device.small.width + 0.5)
                }
                for layout in accessories {
                    let host = UIHostingController(rootView: ChatsLayoutView(layout: layout, now: now)
                        .frame(width: 160, height: 72).environment(\.dynamicTypeSize, typeSize))
                    host.view.frame = CGRect(x: 0, y: 0, width: 160, height: 72)
                    host.view.layoutIfNeeded()
                }
            }
        }
    }

    func testReferenceRendersAreAttached() {
        let device = devices[0]
        for family: WidgetFamily in [.systemSmall, .systemMedium, .systemLarge] {
            for (name, layout) in layouts(for: family) where name.hasPrefix("longName") || name.hasPrefix("normal") {
                for scheme in [ColorScheme.light, .dark] {
                    let frame = size(family, device)
                    let renderer = ImageRenderer(content: ChatsLayoutView(layout: layout, now: now)
                        .padding(margin)
                        .frame(width: frame.width, height: frame.height)
                        .background(WidgetPalette.cell)
                        .environment(\.colorScheme, scheme))
                    renderer.scale = 2
                    guard let image = renderer.uiImage else { continue }
                    let attachment = XCTAttachment(image: image)
                    attachment.name = "\(family)-\(name)-\(scheme)"
                    attachment.lifetime = .keepAlways
                    add(attachment)
                }
            }
        }
    }
}
