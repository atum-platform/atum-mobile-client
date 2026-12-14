import XCTest
import AtumTelemetry

final class DiagnosticBreadcrumbPolicyTests: XCTestCase {
    typealias Raw = DiagnosticBreadcrumb.Raw

    func testTypedCrumbsPassTheirOwnAllowList() {
        let crumbs: [DiagnosticBreadcrumb] = [
            .screen(.chat(.agent)), .screen(.appPage), .sendTapped(following: true, media: false),
            .transcriptFollow(following: false), .transcriptScrollToBottom(.follow, animated: true),
            .replyStreaming(started: true), .scenePhase(.background), .syncState(.offline),
            .requestFailed(phase: "refresh", code: "http_server_status"),
            .flow(.session, stage: "keep_alive", outcome: "renewed", code: nil),
            .flow(.push, stage: "apns_register", outcome: "failed", code: "url_unavailable")
        ]
        for crumb in crumbs {
            XCTAssertEqual(DiagnosticBreadcrumbPolicy.sanitize(crumb.record), crumb.record, "\(crumb)")
        }
        XCTAssertEqual(DiagnosticBreadcrumb.screen(.chat(.appBot)).record.data, ["to": "chat:app_bot"])
    }

    func testUnknownCategoriesAreRejected() {
        for category in ["navigation", "ui.lifecycle", "touch", "http", "console", "sentry.event",
                         "device.orientation", "debug", "Nav", ""] {
            XCTAssertNil(DiagnosticBreadcrumbPolicy.sanitize(Raw(category: category, message: "screen",
                                                                 data: ["to": "home"])), category)
        }
    }

    func testDisallowedKeysAreStripped() {
        let clean = DiagnosticBreadcrumbPolicy.sanitize(Raw(
            category: "chat", message: "send_tapped",
            data: ["following": "true", "room_id": "abc", "user": "alice", "body": "hello", "url": "x"]))
        XCTAssertEqual(clean?.data, ["following": "true"])
    }

    func testContentShapedValuesAreDroppedNotTruncated() {
        let clean = DiagnosticBreadcrumbPolicy.sanitize(Raw(
            category: "net", message: "request_failed",
            data: ["phase": "!room:example.org", "code": "https://example.org/?token=abc"]))
        XCTAssertEqual(clean?.data, [:])

        let unicode = DiagnosticBreadcrumbPolicy.sanitize(Raw(category: "nav", message: "screen",
                                                              data: ["to": "Trò chuyện"]))
        XCTAssertEqual(unicode?.data, [:])
    }

    func testFreeTextMessageDropsTheWholeCrumb() {
        for message in ["Alice said hi", "alice@example.com", "@alice:example.org", "!abc:example.org",
                        "$event", "https://example.org/a", String(repeating: "a", count: 49), "", "UPPER"] {
            XCTAssertNil(DiagnosticBreadcrumbPolicy.sanitize(Raw(category: "chat", message: message)), message)
        }
        XCTAssertNil(DiagnosticBreadcrumbPolicy.sanitize(Raw(category: "chat", message: nil)))
    }

    func testOverlongValuesAreDroppedAndKeyCountIsCapped() {
        let long = String(repeating: "a", count: DiagnosticBreadcrumbPolicy.maxTokenLength + 1)
        let clean = DiagnosticBreadcrumbPolicy.sanitize(Raw(
            category: "chat", message: "send_tapped",
            data: ["following": long, "media": "true", "reason": "follow", "animated": "true",
                   "outcome": "sent", "code": "none"]))
        XCTAssertNil(clean?.data["following"])
        XCTAssertLessThanOrEqual(clean?.data.count ?? 99, DiagnosticBreadcrumbPolicy.maxDataKeys)
        XCTAssertEqual(clean?.data["media"], "true")
    }

    func testUnknownTypeIsRemovedAndOriginFieldsDoNotSurvive() {
        let clean = DiagnosticBreadcrumbPolicy.sanitize(Raw(category: "scene", type: "alice",
                                                            message: "phase", data: ["to": "active"]))
        XCTAssertNil(clean?.type)
    }

    func testOnlyAllowListedSDKAutomaticCrumbsSurvive() {
        let lifecycle = DiagnosticBreadcrumbPolicy.sanitize(Raw(
            category: "app.lifecycle", type: "navigation", data: ["state": "background", "extra": "x"]))
        XCTAssertEqual(lifecycle?.data, ["state": "background"])
        XCTAssertNil(lifecycle?.message)

        XCTAssertNotNil(DiagnosticBreadcrumbPolicy.sanitize(Raw(
            category: "device.event", type: "system", level: .warning, data: ["action": "LOW_MEMORY"])))
        XCTAssertNil(DiagnosticBreadcrumbPolicy.sanitize(Raw(
            category: "device.event", data: ["action": "TIMEZONE_CHANGE", "current_seconds_from_gmt": "25200"])))
        XCTAssertNil(DiagnosticBreadcrumbPolicy.sanitize(Raw(
            category: "device.event", data: ["action": "BATTERY_STATE_CHANGE", "level": "50"])))
        XCTAssertEqual(DiagnosticBreadcrumbPolicy.sanitize(Raw(
            category: "device.connectivity", data: ["connectivity": "wifi"]))?.data, ["connectivity": "wifi"])
        XCTAssertNil(DiagnosticBreadcrumbPolicy.sanitize(Raw(
            category: "app.lifecycle", data: ["state": "Alice's phone"])))
        XCTAssertNil(DiagnosticBreadcrumbPolicy.sanitize(Raw(
            category: "ui.lifecycle", data: ["screen": "ChatViewController", "title": "Alice"])))
    }
}

final class DiagnosticThrottleTests: XCTestCase {
    func testDuplicatesInsideTheWindowAreDropped() {
        var throttle = DiagnosticThrottle(window: 10, perCategoryLimit: 100, duplicateWindow: 1)
        let crumb = DiagnosticBreadcrumb.transcriptScrollToBottom(.follow, animated: false).record
        XCTAssertTrue(throttle.admit(crumb, now: 0))
        XCTAssertFalse(throttle.admit(crumb, now: 0.5))
        XCTAssertTrue(throttle.admit(crumb, now: 2))
    }

    func testARunawayCategoryIsCappedWithoutStarvingOthers() {
        var throttle = DiagnosticThrottle(window: 10, perCategoryLimit: 3, duplicateWindow: 0)
        let on = DiagnosticBreadcrumb.transcriptFollow(following: true).record
        let off = DiagnosticBreadcrumb.transcriptFollow(following: false).record
        let admitted = (0..<20).filter { throttle.admit($0.isMultiple(of: 2) ? on : off, now: Double($0) * 0.01) }
        XCTAssertEqual(admitted.count, 3)
        XCTAssertTrue(throttle.admit(DiagnosticBreadcrumb.scenePhase(.background).record, now: 0.5))
        XCTAssertTrue(throttle.admit(on, now: 11))
    }
}

final class DiagnosticScreenTrackerTests: XCTestCase {
    func testOverlaysStackOverTheBaseScreen() {
        var tracker = DiagnosticScreenTracker()
        XCTAssertEqual(tracker.setBase(.chat(.appBot)), .chat(.appBot))
        XCTAssertEqual(tracker.push(.panel), .panel)
        XCTAssertEqual(tracker.push(.appPage), .appPage)
        XCTAssertNil(tracker.setBase(.chat(.agent)), "an overlay still covers the base")
        XCTAssertEqual(tracker.pop(.appPage), .panel)
        XCTAssertNil(tracker.pop(.settings))
        XCTAssertEqual(tracker.pop(.panel), .chat(.agent))
        XCTAssertNil(tracker.setBase(.chat(.agent)))
    }

    func testScreenTokensAreClosed() {
        XCTAssertEqual(DiagnosticScreen.chat(.company).token, "chat:company")
        XCTAssertEqual(DiagnosticScreen.appPage.token, "app_page")
        XCTAssertEqual(DiagnosticScreen.work.token, "work")
        XCTAssertNotNil(DiagnosticBreadcrumbPolicy.sanitize(DiagnosticBreadcrumb.screen(.work).record))
        for kind in DiagnosticChatKind.allCases {
            XCTAssertNotNil(DiagnosticBreadcrumbPolicy.sanitize(DiagnosticBreadcrumb.screen(.chat(kind)).record))
        }
    }
}

final class DiagnosticTagsTests: XCTestCase {
    func testTagsCarryTechnicalContextOnly() {
        let tags = DiagnosticTags.make(appVersion: "1.0.14", build: "3", machine: "iPhone17,1",
                                       osVersion: "26.2.0", localeIdentifier: "vi_VN@calendar=gregorian",
                                       screen: .chat(.person))
        XCTAssertEqual(tags, ["app.version": "1.0.14", "app.build": "3", "device.family": "iPhone",
                              "device.model": "iPhone17,1", "os.version": "26.2.0", "locale": "vi_VN",
                              "screen": "chat:person"])
        XCTAssertEqual(DiagnosticTags.sanitize(tags), tags)
    }

    func testUnknownOrUnsafeTagsAreRemoved() {
        let clean = DiagnosticTags.sanitize(["account": "alice", "room": "!secret:example.org",
                                             "screen": "chat:agent", "locale": "Trò chuyện",
                                             "user.email": "a@b.c"])
        XCTAssertEqual(clean, ["screen": "chat:agent"])
    }

    func testDeviceAndLocaleNormalisation() {
        XCTAssertEqual(DiagnosticTags.deviceFamily("iPad14,3"), "iPad")
        XCTAssertEqual(DiagnosticTags.deviceFamily("arm64"), "simulator")
        XCTAssertEqual(DiagnosticTags.deviceModel("Alice's iPhone"), "unknown")
        XCTAssertEqual(DiagnosticTags.locale("en-US"), "en_US")
        XCTAssertEqual(DiagnosticTags.locale("zh_Hant_TW"), "zh_TW")
        XCTAssertEqual(DiagnosticTags.locale("vi"), "vi")
        XCTAssertEqual(DiagnosticTags.locale(""), "unknown")
    }
}

final class DiagnosticConsentTests: XCTestCase {
    func testConsentOffDropsEventsAndBreadcrumbs() {
        let gate = DiagnosticReportingGate()
        let crumb = DiagnosticBreadcrumb.scenePhase(.active).record
        let event = ScrubbableCrashEvent(exceptions: [.init(type: "SIGSEGV", value: "SIGSEGV")])
        XCTAssertNotNil(gate.breadcrumb(crumb))
        XCTAssertNotNil(gate.event(event))

        gate.revoke()
        XCTAssertNil(gate.breadcrumb(crumb))
        XCTAssertNil(gate.event(event))
        XCTAssertFalse(gate.isAllowed, "a revoked gate never reopens")

        // A later opt-in starts with a new gate; the old one stays closed, so
        // callbacks and queued crumbs from the earlier run still drop.
        let next = DiagnosticReportingGate()
        XCTAssertNotNil(next.breadcrumb(crumb))
        XCTAssertNil(gate.breadcrumb(crumb))
    }

    func testTrailForwardsNothingWithoutAnInstalledSink() {
        let box = Box()
        let trail = DiagnosticTrail(clock: { 0 })
        trail.record(.scenePhase(.active))
        XCTAssertTrue(box.crumbs.isEmpty)

        trail.install(sink: { box.append($0) }, screenSink: nil)
        trail.record(.scenePhase(.background))
        XCTAssertEqual(box.crumbs.map(\.category), ["scene"])

        trail.install(sink: nil, screenSink: nil)
        trail.record(.syncState(.running))
        XCTAssertEqual(box.crumbs.count, 1, "opting out uninstalls the sink")
    }

    func testTrailTracksScreenAndFollowStateForTheSendCrumb() {
        let box = Box()
        let screens = Box()
        let trail = DiagnosticTrail(clock: { 0 })
        trail.install(sink: { box.append($0) }, screenSink: { screens.appendScreen($0) })
        trail.setBaseScreen(.chat(.agent))
        trail.record(.transcriptFollow(following: false))
        trail.record(.transcriptFollow(following: false))
        XCTAssertEqual(trail.lastFollowing, false)
        trail.pushOverlay(.panel)
        XCTAssertEqual(trail.currentScreen, .panel)
        trail.popOverlay(.panel)
        trail.setBaseScreen(.home)
        XCTAssertNil(trail.lastFollowing, "a new base screen forgets the previous chat's follow state")

        XCTAssertEqual(box.crumbs.filter { $0.message == "follow_changed" }.count, 1)
        XCTAssertEqual(screens.screens, [.launch, .chat(.agent), .panel, .chat(.agent), .home])
        XCTAssertTrue(box.crumbs.allSatisfy { $0.timestamp != nil })
    }

    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var storedCrumbs: [DiagnosticBreadcrumb.Raw] = []
        private var storedScreens: [DiagnosticScreen] = []
        var crumbs: [DiagnosticBreadcrumb.Raw] { lock.withLock { storedCrumbs } }
        var screens: [DiagnosticScreen] { lock.withLock { storedScreens } }
        func append(_ crumb: DiagnosticBreadcrumb.Raw) { lock.withLock { storedCrumbs.append(crumb) } }
        func appendScreen(_ screen: DiagnosticScreen) { lock.withLock { storedScreens.append(screen) } }
    }
}

final class HangEventScrubberTests: XCTestCase {
    func testHangEventKeepsStacksAndSafeCrumbsButNoContent() {
        let event = ScrubbableCrashEvent(
            message: "Alice: are you there?",
            hasUser: true,
            breadcrumbCount: 4,
            breadcrumbs: [
                DiagnosticBreadcrumb.screen(.chat(.agent)).record,
                DiagnosticBreadcrumb.sendTapped(following: true, media: false).record,
                .init(category: "chat", message: "Alice: are you there?"),
                .init(category: "ui.lifecycle", data: ["title": "Alice"])
            ],
            extraKeyCount: 1,
            tags: ["screen": "chat:agent", "room": "!abc:example.org"],
            exceptions: [.init(type: "Fatal App Hang Fully Blocked",
                               value: "App hanging between 2.1 and 2.3 seconds.",
                               mechanism: .init(type: "AppHang", hasData: true),
                               frames: [.init(fileName: "/private/var/build/Atum/App/Chat/Views/TranscriptView.swift",
                                              package: "/private/var/containers/Atum", contextLine: "secret")])],
            threads: [.init(name: "main", frames: [.init(fileName: "SwiftUI")]),
                      .init(name: "alice-worker", frames: [])],
            debugImages: [.init(codeFile: "/private/var/containers/Bundle/Atum.app/Atum")]
        )

        let clean = CrashEventScrubber.scrub(event)

        XCTAssertNil(clean.message)
        XCTAssertFalse(clean.hasUser)
        XCTAssertEqual(clean.extraKeyCount, 0)
        XCTAssertEqual(clean.breadcrumbs.map(\.message), ["screen", "send_tapped"])
        XCTAssertEqual(clean.breadcrumbCount, 2)
        XCTAssertEqual(clean.tags, ["screen": "chat:agent"])
        XCTAssertEqual(clean.exceptions.first?.value, "App hanging between 2.1 and 2.3 seconds.")
        XCTAssertFalse(clean.exceptions.first?.mechanism?.hasData ?? true)
        XCTAssertEqual(clean.exceptions.first?.frames?.first?.fileName, "TranscriptView.swift")
        XCTAssertNil(clean.exceptions.first?.frames?.first?.package)
        XCTAssertNil(clean.exceptions.first?.frames?.first?.contextLine)
        XCTAssertEqual(clean.threads.count, 2, "every thread's stack is kept")
        XCTAssertTrue(clean.threads.allSatisfy { $0.name == nil })
        XCTAssertEqual(clean.debugImages.first?.codeFile, "Atum")
        XCTAssertEqual(CrashEventScrubber.scrub(clean), clean, "scrubbing is idempotent")
    }

    func testOnlySDKDiagnosticValuesSurviveAndOnlyWhenSafe() {
        let metricKit = CrashEventScrubber.scrub(ScrubbableCrashEvent(exceptions: [
            .init(type: "MXHangDiagnostic", value: "MXHangDiagnostic hangDuration:4 sec",
                  mechanism: .init(type: "mx_hang_diagnostic"))]))
        XCTAssertEqual(metricKit.exceptions.first?.value, "MXHangDiagnostic hangDuration:4 sec")

        let watchdog = CrashEventScrubber.scrub(ScrubbableCrashEvent(exceptions: [
            .init(type: "WatchdogTermination",
                  value: "The OS watchdog terminated your app, possibly because it overused RAM.",
                  mechanism: .init(type: "watchdog_termination"))]))
        XCTAssertNotNil(watchdog.exceptions.first?.value?.range(of: "watchdog"))

        let unsafeHang = CrashEventScrubber.scrub(ScrubbableCrashEvent(exceptions: [
            .init(type: "App Hanging", value: "App hanging in !room:example.org /var/mobile/alice",
                  mechanism: .init(type: "AppHang"))]))
        XCTAssertEqual(unsafeHang.exceptions.first?.value, "App Hanging")

        let appException = CrashEventScrubber.scrub(ScrubbableCrashEvent(exceptions: [
            .init(type: "NSInvalidArgumentException", value: "unrecognized selector sent to instance",
                  mechanism: .init(type: "nsexception"))]))
        XCTAssertEqual(appException.exceptions.first?.value, "NSInvalidArgumentException")
    }
}
