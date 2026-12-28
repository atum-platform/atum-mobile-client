import XCTest
@testable import AtumChat

final class MobileWorkPresentationTests: XCTestCase {
    typealias P = MobileWorkPresentation

    // MARK: - Copy tokens

    func testPendingStringsResolveInEveryLocale() {
        for locale in WorkPendingCopy.locales {
            let text = P.Text.pending(.groupNeedsYou).pendingString(locale: locale)
            XCTAssertEqual(text, WorkPendingCopy.text(.groupNeedsYou, locale: locale))
            XCTAssertFalse(text?.isEmpty ?? true)
        }
        XCTAssertEqual(P.Text.pending(.headerSubtitleHost, .text("Studio")).pendingString(locale: "en"), "On Studio")
        XCTAssertEqual(P.Text.pending(.stepsCount, .count(4)).pendingString(locale: "en"), "4 steps")
        XCTAssertEqual(P.Text.pending(.stepsCount, .count(4)).pendingString(locale: "vi"), "4 bước")
        XCTAssertNil(P.Text.pinned(.justNow).pendingString(locale: "en"))
    }

    func testPinnedKeysAreTheFortyThreeLockedExportKeys() {
        // 40 RD-7 keys + 3 reused by the literal graft (reconnect, signOutPendingTitle, linkHeld).
        XCTAssertEqual(P.PinnedKey.allCases.count, 43)
        XCTAssertEqual(Set(P.PinnedKey.allCases.map(\.rawValue)).count, 43)
        for key in P.PinnedKey.allCases {
            XCTAssertTrue(["desktop.", "src.", "shared."].contains { key.rawValue.hasPrefix($0) }, key.rawValue)
        }
    }

    func testDiffSummaryAcrossLocales() {
        let one = P.diff(files: 1, additions: 3, deletions: 2)
        XCTAssertEqual(one?.pendingString(locale: "en"), "1 file · +3 −2")
        let many = P.diff(files: 4, additions: 120, deletions: 7)
        XCTAssertEqual(many?.pendingString(locale: "en"), "4 files · +120 −7")
        XCTAssertEqual(many?.pendingString(locale: "vi"), "4 tệp · +120 −7")
        for locale in WorkPendingCopy.locales {
            let text = many?.pendingString(locale: locale) ?? ""
            XCTAssertTrue(text.contains("120"), locale)
            XCTAssertFalse(text.contains("%"), locale)
        }
        XCTAssertNil(P.diff(files: 0, additions: 0, deletions: 0))
    }

    func testCountsAndBadges() {
        XCTAssertNil(P.steps(0))
        XCTAssertEqual(P.steps(1), .pending(.stepsOne))
        XCTAssertEqual(P.steps(7), .pending(.stepsCount, .count(7)))
        XCTAssertNil(P.pendingCount(0))
        XCTAssertEqual(P.pendingCount(1), .pending(.pendingCountOne))
        XCTAssertEqual(P.pendingCount(3)?.pendingString(locale: "en"), "3 items need you")
        XCTAssertEqual(P.badgeAccessibility(1)?.pendingString(locale: "en"), "1 approval waiting")
        XCTAssertEqual(P.badgeAccessibility(5)?.pendingString(locale: "en"), "5 approvals waiting")
        XCTAssertNil(P.badgeAccessibility(0))
        XCTAssertEqual(P.badgeNumber(4), "4")
        XCTAssertEqual(P.badgeNumber(250), "99+")
        XCTAssertNil(P.badgeNumber(0))
    }

    // MARK: - Time

    func testTimestampsParseWithAndWithoutFractions() {
        XCTAssertNotNil(P.parseTimestamp("2026-12-13T08:00:00Z"))
        XCTAssertNotNil(P.parseTimestamp("2026-12-13T08:00:00.123Z"))
        XCTAssertNotNil(P.parseTimestamp("2026-12-13T15:00:00+07:00"))
        XCTAssertNil(P.parseTimestamp("yesterday"))
        XCTAssertNil(P.parseTimestamp(nil))
    }

    func testUpdatedUsesJustNowUnderAMinute() throws {
        let date = try XCTUnwrap(P.parseTimestamp("2026-12-13T08:00:00Z"))
        XCTAssertEqual(P.updated("2026-12-13T08:00:00Z", now: date.addingTimeInterval(30), language: "en"),
                       .pinned(.justNow))
        guard case let .pending(key, .text(phrase))? = P.updated("2026-12-13T08:00:00Z",
                                                                  now: date.addingTimeInterval(600),
                                                                  language: "en") else {
            return XCTFail("expected Updated {time}")
        }
        XCTAssertEqual(key, .updatedRelative)
        XCTAssertTrue(phrase.contains("10"), phrase)
        XCTAssertNil(P.updated(nil, now: date, language: "en"))
    }

    func testRelativePhraseIsLocalizedAndNeverFuture() throws {
        let date = try XCTUnwrap(P.parseTimestamp("2026-12-13T08:00:00Z"))
        let en = P.relativePhrase(for: date, now: date.addingTimeInterval(7200), language: "en")
        let ja = P.relativePhrase(for: date, now: date.addingTimeInterval(7200), language: "ja")
        XCTAssertNotEqual(en, ja)
        XCTAssertTrue(ja.contains("2"), ja)
        let future = P.relativePhrase(for: date.addingTimeInterval(3600), now: date, language: "en")
        XCTAssertFalse(future.lowercased().hasPrefix("in "), future)
    }

    func testLastSeenAndLastUpdated() throws {
        let date = try XCTUnwrap(P.parseTimestamp("2026-12-13T08:00:00Z"))
        guard case .pending(.hostLastSeen, .text)? = P.lastSeen("2026-12-13T08:00:00Z",
                                                               now: date.addingTimeInterval(3600),
                                                               language: "vi") else {
            return XCTFail("expected Last seen")
        }
        guard case .pending(.detailLastUpdated, .text)? = P.lastUpdated("2026-12-13T08:00:00Z", now: date,
                                                                       language: "en") else {
            return XCTFail("expected Last updated")
        }
        XCTAssertNil(P.lastSeen(nil, now: date, language: "en"))
    }

    func testWorkedForDuration() {
        XCTAssertNil(P.workedFor(milliseconds: 500, language: "en"))
        guard case let .pinned(key, .text(duration))? = P.workedFor(milliseconds: 125_000, language: "en") else {
            return XCTFail("expected Worked for")
        }
        XCTAssertEqual(key, .workedFor)
        XCTAssertTrue(duration.contains("2"), duration)
        XCTAssertNotNil(P.durationPhrase(milliseconds: 4_000_000, language: "zh"))
    }

    func testLocaleIdentifiers() {
        XCTAssertEqual(P.localeIdentifier("zh"), "zh-Hans")
        XCTAssertEqual(P.localeIdentifier("zh-Hant"), "zh-Hant")
        XCTAssertEqual(P.localeIdentifier("zh_TW"), "zh-Hant")
        XCTAssertEqual(P.localeIdentifier("vi-VN"), "vi")
        XCTAssertEqual(P.localeIdentifier("en"), "en")
    }

    // MARK: - Pairing code

    func testPairingCodeFormatting() {
        XCTAssertEqual(P.groupedPairingCode("042819"), "042 819")
        XCTAssertEqual(P.groupedPairingCode("123 456"), "123 456")
        XCTAssertEqual(P.spokenPairingCode("042819"), "0 4 2 8 1 9")
        XCTAssertNil(P.groupedPairingCode("12345"))
        XCTAssertNil(P.groupedPairingCode("1234567"))
        XCTAssertNil(P.groupedPairingCode("12a456"))
        XCTAssertNil(P.groupedPairingCode("١٢٣٤٥٦"))
        XCTAssertNil(P.groupedPairingCode(nil))
        XCTAssertEqual(P.Text.pending(.pairingCodeAccessibilityLabel, .text(P.spokenPairingCode("042819")!))
            .pendingString(locale: "en"), "Pairing code 0 4 2 8 1 9")
    }

    // MARK: - Filtering & search

    private let rows: [P.ThreadFacts] = [
        .init(id: "a", title: "Fix login crash", project: "atum-mobile", branch: "fix/login", state: .needsYou,
              pendingKind: .approval),
        .init(id: "b", title: "Sửa lỗi đăng nhập", project: "web", branch: nil, state: .running, pendingKind: nil),
        .init(id: "c", title: "Release notes", project: "docs", branch: "main", state: .failed, pendingKind: nil),
        .init(id: "d", title: "", project: "", branch: nil, state: .idle, pendingKind: nil),
    ]

    func testSearchMatchesTitleProjectAndBranchInsensitively() {
        XCTAssertEqual(P.filter(rows, query: "LOGIN", status: .all).map(\.id), ["a"])
        XCTAssertEqual(P.filter(rows, query: "dang nhap", status: .all).map(\.id), ["b"])
        XCTAssertEqual(P.filter(rows, query: "Đăng", status: .all).map(\.id), ["b"])
        XCTAssertEqual(P.filter(rows, query: "fix/login", status: .all).map(\.id), ["a"])
        XCTAssertEqual(P.filter(rows, query: "atum crash", status: .all).map(\.id), ["a"])
        XCTAssertEqual(P.filter(rows, query: "atum notes", status: .all).map(\.id), [])
        XCTAssertEqual(P.filter(rows, query: "   ", status: .all).count, 4)
    }

    func testStatusFilter() {
        XCTAssertEqual(P.filter(rows, query: "", status: .needsYou).map(\.id), ["a"])
        XCTAssertEqual(P.filter(rows, query: "", status: .running).map(\.id), ["b"])
        XCTAssertEqual(P.filter(rows, query: "", status: .failed).map(\.id), ["c"])
        XCTAssertEqual(P.filter(rows, query: "", status: .idle).map(\.id), ["d"])
        XCTAssertEqual(P.filter(rows, query: "release", status: .running).map(\.id), [])
        XCTAssertFalse(P.isFiltering(query: " ", status: .all))
        XCTAssertTrue(P.isFiltering(query: "x", status: .all))
        XCTAssertTrue(P.isFiltering(query: "", status: .failed))
        XCTAssertEqual(P.StatusFilter.all.title, .pinned(.filterAll))
    }

    func testRowStatusAndUntitledFallbacks() {
        XCTAssertEqual(P.status(.needsYou, pendingKind: .approval).text, .pending(.statusWaitingApproval))
        XCTAssertEqual(P.status(.needsYou, pendingKind: .question).text, .pending(.statusWaitingQuestion))
        XCTAssertEqual(P.status(.needsYou, pendingKind: nil).text, .pending(.groupNeedsYou))
        XCTAssertEqual(P.status(.running, pendingKind: nil).text, .pinned(.running))
        XCTAssertEqual(P.status(.failed, pendingKind: nil).tone, .danger)
        XCTAssertEqual(P.status(.idle, pendingKind: nil).text, .pending(.statusIdle))
        XCTAssertEqual(P.title("  "), .pending(.untitledThread))
        XCTAssertNil(P.title("Build"))
        XCTAssertEqual(P.project(""), .pending(.untitledProject))
        XCTAssertEqual(P.Group.needsYou.title, .pending(.groupNeedsYou))
        XCTAssertEqual(P.Group.running.title, .pinned(.running))
        XCTAssertEqual(P.Group.recent.title, .pinned(.recent))
    }

    // MARK: - Hosts

    func testEveryHostPhaseHasBadgeAndNotice() {
        let phases: [P.HostPhase] = [
            .ready, .needsSetupOnMac(pairingCode: "123456"), .workNotSetUp, .needsWorkUpdate, .restricted,
            .offline(lastSeenAt: nil), .sleeping(lastSeenAt: nil), .unavailable, .removed,
        ]
        let badges = phases.map { P.hostBadge($0).text }
        XCTAssertEqual(badges, [
            .pending(.hostOnline), .pending(.hostNeedsSetupBadge), .pending(.hostWorkNotEnabledBadge),
            .pending(.hostUpdateRequiredBadge), .pending(.hostRestrictedBadge), .pinned(.offline),
            .pending(.hostAsleep), .pinned(.unavailable), .pinned(.unavailable),
        ])
        XCTAssertNil(P.hostNotice(.ready, host: "Studio"))
        XCTAssertEqual(P.hostNotice(.offline(lastSeenAt: "2026-12-13T08:00:00Z"), host: "Studio")?.title
            .pendingString(locale: "en"), "Studio is offline")
        XCTAssertEqual(P.hostNotice(.sleeping(lastSeenAt: nil), host: "Studio")?.title.pendingString(locale: "en"),
                       "Studio is asleep")
        XCTAssertEqual(P.hostNotice(.needsSetupOnMac(pairingCode: nil), host: "Studio")?.title
            .pendingString(locale: "en"), "Connect to Studio")
        XCTAssertEqual(P.hostNotice(.restricted, host: "Studio")?.body, .pending(.hostRestrictedBody))
        XCTAssertEqual(P.hostNotice(.workNotSetUp, host: "Studio")?.body, .pending(.hostWorkNotEnabledBody))
        XCTAssertEqual(P.hostNotice(.needsWorkUpdate, host: "Studio")?.body, .pending(.hostUpdateRequiredBody))
        XCTAssertEqual(P.hostNotice(.unavailable, host: "Studio")?.body, .pending(.errorMacUnreachableBody))
        XCTAssertEqual(P.hostNotice(.removed, host: "Studio")?.title, .pending(.hostRemovedNotice))
        XCTAssertTrue(P.opensPairing(.needsSetupOnMac(pairingCode: nil)))
        XCTAssertFalse(P.opensPairing(.ready))
        XCTAssertTrue(P.canList(.ready))
        XCTAssertFalse(P.canList(.offline(lastSeenAt: nil)))
    }

    // MARK: - Root & empty states

    func testRootStatePrecedence() {
        func root(offline: Bool = false, known: Bool = true, entitled: Bool = true, loaded: Bool = true,
                  failed: Bool = false, hosts: Int = 1, selected: P.HostPhase? = .ready,
                  list: P.ListPhase = .live) -> P.RootState {
            P.rootState(isOffline: offline, capabilityKnown: known, entitled: entitled, hostsLoaded: loaded,
                        hostsFailed: failed, hostCount: hosts, selectedHost: selected, list: list)
        }
        XCTAssertEqual(root(offline: true, known: false), .phoneOffline)
        XCTAssertEqual(root(known: false), .loading)
        XCTAssertEqual(root(entitled: false), .featureUnavailable)
        XCTAssertEqual(root(failed: true, hosts: 0), .hostsFailed)
        XCTAssertEqual(root(loaded: false, hosts: 0), .loading)
        XCTAssertEqual(root(hosts: 0), .noMac)
        XCTAssertEqual(root(selected: nil), .loading)
        XCTAssertEqual(root(selected: .sleeping(lastSeenAt: nil)), .host(.sleeping(lastSeenAt: nil)))
        XCTAssertEqual(root(list: .noProjectsShared), .list(.noProjectsShared))
    }

    func testEmptyContentForEveryState() {
        func content(_ state: P.RootState, filtering: Bool = false, rows: Int = 0) -> P.EmptyContent? {
            P.emptyContent(state, host: "Studio", filtering: filtering, visibleRows: rows)
        }
        XCTAssertNil(content(.loading))
        XCTAssertEqual(content(.phoneOffline)?.notice.title, .pending(.errorPhoneOfflineTitle))
        XCTAssertEqual(content(.featureUnavailable)?.notice.title, .pending(.errorFeatureUnavailableTitle))
        XCTAssertEqual(content(.hostsFailed)?.action, .retry)
        XCTAssertEqual(content(.noMac)?.action, .sendMacLink)
        XCTAssertEqual(content(.host(.needsSetupOnMac(pairingCode: "123456")))?.action, .showPairingCode)
        XCTAssertNil(content(.host(.ready)))
        XCTAssertNil(content(.list(.loading)))
        XCTAssertNil(content(.list(.live), rows: 3))
        XCTAssertEqual(content(.list(.live))?.notice.title, .pending(.emptyNoTasksTitle))
        XCTAssertEqual(content(.list(.live), filtering: true)?.action, .clearFilters)
        XCTAssertNil(content(.list(.refreshing)))
        XCTAssertEqual(content(.list(.empty))?.notice.title, .pending(.emptyNoTasksTitle))
        XCTAssertEqual(content(.list(.noProjectsShared))?.notice.title, .pending(.emptyNoProjectsTitle))
        XCTAssertEqual(content(.list(.unavailable))?.notice.title, .pending(.errorVisibilityUnavailableTitle))
        XCTAssertEqual(content(.list(.offline))?.notice.title, .pending(.errorMacUnreachableTitle, .text("Studio")))
        XCTAssertEqual(content(.list(.asleep))?.notice.title, .pending(.emptyMacAsleepTitle, .text("Studio")))
        XCTAssertEqual(content(.list(.denied))?.notice.title, .pending(.errorAccessRemovedTitle))
        XCTAssertEqual(content(.list(.updateRequired))?.notice.body, .pending(.hostUpdateRequiredBody))
    }

    // MARK: - Detail

    func testDetailBanners() {
        XCTAssertNil(P.detailBanner(.live, phoneOffline: false, host: "Studio"))
        XCTAssertNil(P.detailBanner(.loading, phoneOffline: false, host: "Studio"))
        XCTAssertEqual(P.detailBanner(.refreshing, phoneOffline: false, host: "S")?.title, .pending(.detailRefreshing))
        XCTAssertEqual(P.detailBanner(.replaced, phoneOffline: false, host: "S")?.title,
                       .pending(.detailReplacedNotice))
        XCTAssertEqual(P.detailBanner(.withdrawn, phoneOffline: false, host: "S")?.body,
                       .pending(.detailWithdrawnBody))
        XCTAssertEqual(P.detailBanner(.offline, phoneOffline: true, host: "S")?.title, .pending(.detailOfflineNotice))
        XCTAssertEqual(P.detailBanner(.offline, phoneOffline: false, host: "Studio")?.title
            .pendingString(locale: "en"), "Lost connection to Studio. Thread content was cleared for privacy.")
        XCTAssertEqual(P.detailBanner(.denied, phoneOffline: false, host: "S")?.title,
                       .pending(.errorAccessRemovedTitle))
        XCTAssertEqual(P.detailBanner(.unavailable, phoneOffline: false, host: "S")?.tone, .danger)
        XCTAssertTrue(P.detailReloads(.refreshing))
        XCTAssertTrue(P.detailReloads(.replaced))
        XCTAssertFalse(P.detailReloads(.withdrawn))
        XCTAssertEqual(P.readOnlyBanner(replyGranted: false, decideGranted: false)?.title,
                       .pending(.detailReadOnlyBanner))
        XCTAssertNil(P.readOnlyBanner(replyGranted: true, decideGranted: false))
    }

    func testWorkItemsAreKindOnly() {
        for kind in P.WorkKind.allCases {
            let running = P.workItem(kind, status: .running)
            let done = P.workItem(kind, status: .done)
            let failed = P.workItem(kind, status: .failed)
            XCTAssertNotEqual(running, done, kind.rawValue)
            XCTAssertEqual(done, failed, kind.rawValue)
            guard case let .pending(key, nil) = running else { return XCTFail(kind.rawValue) }
            XCTAssertTrue(key.rawValue.hasSuffix("Running"), key.rawValue)
        }
        XCTAssertEqual(P.workItem(.command, status: .done).pendingString(locale: "en"), "Ran a command")
        XCTAssertNil(P.workItemBadge(.running))
        XCTAssertEqual(P.workItemBadge(.done)?.text, .pinned(.done))
        XCTAssertEqual(P.workItemBadge(.failed)?.text, .pinned(.failed))
        XCTAssertEqual(P.role(owner: true), .pending(.roleOwner))
        XCTAssertEqual(P.role(owner: false), .pending(.roleAssistant))
    }

    // MARK: - Approvals

    func testApprovalNoticesSeparateRecordedDeliveryAndResolution() {
        XCTAssertNil(P.approvalNotice(.idle))
        XCTAssertNil(P.approvalNotice(.confirming))
        XCTAssertNil(P.approvalNotice(.submitting))
        XCTAssertEqual(P.approvalNotice(.recordedPending(.allowOnce, promptCancelled: false))?.title,
                       .pending(.approvalRecordedAllowPending))
        XCTAssertEqual(P.approvalNotice(.recordedPending(.deny, promptCancelled: false))?.title,
                       .pending(.approvalRecordedDenyPending))
        let cancelled = P.approvalNotice(.recordedPending(.deny, promptCancelled: true))
        XCTAssertEqual(cancelled?.title, .pending(.approvalPromptCancelledNotice))
        XCTAssertEqual(cancelled?.body, .pending(.approvalRecordedDenyPending))
        XCTAssertEqual(P.approvalNotice(.delivered(.allowOnce))?.title, .pending(.approvalDeliveredAllow))
        XCTAssertEqual(P.approvalNotice(.delivered(.deny))?.title, .pending(.approvalDeliveredDeny))
        XCTAssertEqual(P.approvalNotice(.deliveryFailed)?.title, .pending(.approvalDeliveryFailed))
        XCTAssertEqual(P.approvalNotice(.deliveryUnknown)?.title, .pending(.approvalDeliveryUnknown))
        XCTAssertEqual(P.approvalNotice(.resolvedThisPhone(.allowOnce))?.title, .pending(.requestResolvedThisPhone))
        XCTAssertEqual(P.approvalNotice(.resolvedElsewhere(.deny))?.title, .pending(.requestResolvedElsewhere))
        XCTAssertEqual(P.approvalNotice(.resolvedElsewhere(.allowOnce))?.title,
                       .pending(.approvalResolvedOtherDecision))
        XCTAssertEqual(P.approvalNotice(.actionOutcomeUnknown)?.title, .pending(.actionOutcomeUnknownTitle))
        XCTAssertEqual(P.approvalNotice(.actionOutcomeUnknown)?.body, .pending(.actionOutcomeUnknownBody))
        XCTAssertEqual(P.approvalNotice(.actionRejected(.other))?.title, .pending(.actionRejectedTitle))
        XCTAssertEqual(P.approvalNotice(.actionRejected(.evidenceChanged))?.title,
                       .pending(.approvalEvidenceChangedNotice))
        XCTAssertEqual(P.approvalNotice(.actionRejected(.challengeExpired))?.title,
                       .pending(.approvalChallengeExpiredNotice))
        XCTAssertEqual(P.approvalNotice(.actionRejected(.evidenceRequired))?.title,
                       .pending(.approvalDenyOnlyNotice))
        XCTAssertEqual(P.approvalNotice(.actionRejected(.notGranted))?.title, .pending(.approvalNotGrantedNotice))
        XCTAssertEqual(P.approvalNotice(.actionRejected(.rateLimited))?.title, .pinned(.rateLimited))
        XCTAssertEqual(P.approvalNotice(.actionRejected(.sessionExpired))?.title, .pinned(.sessionExpiredTitle))
        XCTAssertEqual(P.approvalNotice(.actionRejected(.offline))?.title, .pending(.errorPhoneOfflineTitle))
        XCTAssertEqual(P.approvalNotice(.expired)?.title, .pending(.approvalExpiredNotice))
        XCTAssertEqual(P.approvalNotice(.cancelled)?.title, .pending(.approvalCancelledNotice))
    }

    func testApprovalRetryMirrorsStore() {
        let retryable: [P.ApprovalPhase] = [.idle, .deliveryFailed, .deliveryUnknown, .actionRejected(.other)]
        let locked: [P.ApprovalPhase] = [
            .confirming, .submitting, .recordedPending(.allowOnce, promptCancelled: false), .delivered(.deny),
            .resolvedThisPhone(.deny), .resolvedElsewhere(.other), .actionOutcomeUnknown, .expired, .cancelled,
        ]
        XCTAssertTrue(retryable.allSatisfy(\.allowsRetry))
        XCTAssertTrue(locked.allSatisfy { !$0.allowsRetry })
    }

    func testApprovalActionsGateOnEvidenceGrantAndOutcome() {
        func actions(pending: Bool = true, allow: Bool = true, deny: Bool = true, granted: Bool = true,
                     verified: Bool = true, online: Bool = true, phase: P.ApprovalPhase = .idle) -> P.ApprovalActions {
            P.approvalActions(pending: pending, remoteAllow: allow, remoteDeny: deny, decideGranted: granted,
                              evidenceVerified: verified, online: online, phase: phase)
        }
        let open = actions()
        XCTAssertTrue(open.allowEnabled && open.denyEnabled)
        XCTAssertNil(open.restriction)

        let unverified = actions(verified: false)
        XCTAssertFalse(unverified.showsAllow)
        XCTAssertFalse(unverified.allowEnabled)
        XCTAssertTrue(unverified.denyEnabled)
        XCTAssertEqual(unverified.restriction?.title, .pending(.approvalDenyOnlyNotice))

        let denyOnly = actions(allow: false)
        XCTAssertFalse(denyOnly.showsAllow)
        XCTAssertEqual(denyOnly.restriction?.title, .pending(.approvalDenyOnlyNotice))

        let notGranted = actions(granted: false)
        XCTAssertFalse(notGranted.showsAllow || notGranted.showsDeny)
        XCTAssertEqual(notGranted.restriction?.title, .pending(.approvalNotGrantedNotice))

        for phase: P.ApprovalPhase in [.confirming, .submitting, .actionOutcomeUnknown,
                                       .recordedPending(.deny, promptCancelled: false), .expired, .cancelled] {
            let locked = actions(phase: phase)
            XCTAssertFalse(locked.allowEnabled, "\(phase)")
            XCTAssertFalse(locked.denyEnabled, "\(phase)")
        }
        XCTAssertTrue(actions(phase: .actionRejected(.evidenceChanged)).allowEnabled)
        XCTAssertFalse(actions(online: false).denyEnabled)
        XCTAssertFalse(actions(pending: false).showsDeny)
    }

    func testEvidenceRowsComeOnlyFromVerifiedFields() {
        let line = P.evidenceRows(line: "npm test", argv: nil, cwd: "/repo", timeoutMs: 30_500, background: true,
                                  reason: "Run the suite")
        XCTAssertEqual(line, [.command("npm test"), .workingFolder("/repo"), .timeout(seconds: 31), .background,
                              .reason("Run the suite")])
        let argv = P.evidenceRows(line: nil, argv: ["git", "push", "origin"], cwd: nil, timeoutMs: nil,
                                  background: false, reason: nil)
        XCTAssertEqual(argv, [.command("git"), .arguments(["push", "origin"])])
        XCTAssertEqual(P.EvidenceRow.reason("x").label, .pending(.approvalAgentReasonLabel))
        XCTAssertEqual(P.Text.pending(.approvalTimeoutValue, .count(31)).pendingString(locale: "en"), "31 s")
    }

    // MARK: - Questions

    func testQuestionNotices() {
        XCTAssertNil(P.questionNotice(.idle))
        XCTAssertNil(P.questionNotice(.submitting))
        XCTAssertEqual(P.questionNotice(.recordedPending)?.title, .pending(.questionRecordedPending))
        XCTAssertEqual(P.questionNotice(.deliveryUnknown)?.title, .pending(.questionRecordedPending))
        XCTAssertEqual(P.questionNotice(.delivered)?.title, .pending(.questionDelivered))
        XCTAssertEqual(P.questionNotice(.deliveryFailed)?.title, .pending(.questionDeliveryFailed))
        XCTAssertEqual(P.questionNotice(.resolvedThisPhone)?.title, .pending(.requestResolvedThisPhone))
        XCTAssertEqual(P.questionNotice(.resolvedElsewhere)?.title, .pending(.requestResolvedElsewhere))
        XCTAssertEqual(P.questionNotice(.actionOutcomeUnknown)?.title, .pending(.actionOutcomeUnknownTitle))
        XCTAssertEqual(P.questionNotice(.actionRejected(.invalidAnswer))?.title,
                       .pending(.questionInvalidAnswerNotice))
        XCTAssertEqual(P.questionNotice(.actionRejected(.answerUnsupported))?.body,
                       .pending(.questionReviewOnMacBody))
        XCTAssertEqual(P.questionNotice(.actionRejected(.other))?.title, .pending(.actionRejectedTitle))
        XCTAssertEqual(P.questionNotice(.expired)?.title, .pinned(.expired))
        XCTAssertEqual(P.questionNotice(.cancelled)?.title, .pending(.statusCancelled))
        XCTAssertTrue([P.QuestionPhase.idle, .deliveryFailed, .deliveryUnknown, .actionRejected(.other)]
            .allSatisfy(\.allowsRetry))
        XCTAssertFalse([P.QuestionPhase.submitting, .recordedPending, .delivered, .actionOutcomeUnknown,
                        .resolvedElsewhere, .expired].contains(where: \.allowsRetry))
    }

    func testQuestionInteractivity() {
        XCTAssertTrue(P.questionIsInteractive(remoteAnswer: true, hasQuestions: true, pending: true))
        XCTAssertFalse(P.questionIsInteractive(remoteAnswer: false, hasQuestions: true, pending: true))
        XCTAssertFalse(P.questionIsInteractive(remoteAnswer: true, hasQuestions: false, pending: true))
        XCTAssertFalse(P.questionIsInteractive(remoteAnswer: true, hasQuestions: true, pending: false))
    }

    func testSingleSelectAnswerValidation() {
        let spec = P.QuestionSpec(id: "q", multiSelect: false, required: true, allowCustom: true,
                                  optionIndices: [0, 1, 2])
        XCTAssertEqual(spec.hint, .pending(.questionSingleSelectHint))
        var draft = P.AnswerDraft()
        XCTAssertNil(P.validate(draft, spec: spec))
        draft = P.toggle(1, in: draft, spec: spec)
        XCTAssertEqual(P.validate(draft, spec: spec), .selected([1]))
        draft = P.toggle(2, in: draft, spec: spec)
        XCTAssertEqual(draft.selected, [2])
        draft = P.toggle(2, in: draft, spec: spec)
        XCTAssertEqual(draft.selected, [])
        draft.custom = "  Use staging  "
        XCTAssertEqual(P.validate(draft, spec: spec), .custom("Use staging"))
        XCTAssertNil(P.validate(P.AnswerDraft(selected: [9]), spec: spec))
        XCTAssertNil(P.validate(P.AnswerDraft(skipped: true), spec: spec))
    }

    func testMultiSelectAndOptionalValidation() {
        let spec = P.QuestionSpec(id: "q", multiSelect: true, required: false, allowCustom: false,
                                  optionIndices: [0, 1, 2])
        XCTAssertEqual(spec.hint, .pending(.questionMultiSelectHint))
        XCTAssertFalse(spec.allowsSkip, "Optional question with choices must not offer Skip")
        var draft = P.toggle(2, in: P.AnswerDraft(), spec: spec)
        draft = P.toggle(0, in: draft, spec: spec)
        // Pinned contract (`work-phone/v1` §1.6): preserve tap order (2 then 0, never sorted!).
        XCTAssertEqual(P.validate(draft, spec: spec), .selected([2, 0]))
        XCTAssertNil(P.validate(P.AnswerDraft(), spec: spec))
        XCTAssertNil(P.validate(P.AnswerDraft(skipped: true), spec: spec))
        XCTAssertNil(P.validate(P.AnswerDraft(custom: "free text"), spec: spec))
        XCTAssertNil(P.validate(P.AnswerDraft(selected: [0], custom: "mixed"), spec: spec))

        // Optional question with NO options DOES allow Skip.
        let freeOptional = P.QuestionSpec(id: "opt_free", multiSelect: false, required: false, allowCustom: true,
                                          optionIndices: [])
        XCTAssertTrue(freeOptional.allowsSkip)
        XCTAssertEqual(P.validate(P.AnswerDraft(), spec: freeOptional), .skipped)
        XCTAssertEqual(P.validate(P.AnswerDraft(skipped: true), spec: freeOptional), .skipped)
        XCTAssertEqual(P.validate(P.AnswerDraft(custom: "note"), spec: freeOptional), .custom("note"))

        let required = P.QuestionSpec(id: "r", multiSelect: false, required: true, allowCustom: false,
                                      optionIndices: [0])
        XCTAssertNil(P.validateAll(["q": draft], specs: [spec, required]))
        // Optional question with choices left unanswered is omitted (NOT sent as `.skipped`).
        XCTAssertEqual(P.validateAll(["r": P.AnswerDraft(selected: [0])], specs: [spec, required]),
                       ["r": .selected([0])])
        XCTAssertEqual(P.validateAll(["q": draft, "r": P.AnswerDraft(selected: [0])], specs: [spec, required]),
                       ["q": .selected([2, 0]), "r": .selected([0])])
    }

    // MARK: - Replies

    func testReplyNotices() {
        XCTAssertNil(P.replyNotice(.idle))
        XCTAssertEqual(P.replyNotice(.sending)?.title, .pending(.replySending))
        XCTAssertEqual(P.replyNotice(.started)?.title, .pending(.replyStartedNotice))
        XCTAssertEqual(P.replyNotice(.queued)?.title, .pending(.replyQueuedNotice))
        XCTAssertEqual(P.replyNotice(.actionOutcomeUnknown)?.title, .pending(.actionOutcomeUnknownTitle))
        XCTAssertEqual(P.replyNotice(.notGranted)?.title, .pending(.replyNotGrantedNotice))
        XCTAssertEqual(P.replyNotice(.failed(.tooLong))?.title, .pending(.replyTooLongNotice))
        XCTAssertEqual(P.replyNotice(.failed(.conflict))?.title, .pending(.replyConflictNotice))
        XCTAssertEqual(P.replyNotice(.failed(.notGranted))?.title, .pending(.replyNotGrantedNotice))
        XCTAssertEqual(P.replyNotice(.failed(.offline))?.title, .pending(.replyFailedNotice))
        XCTAssertEqual(P.replyNotice(.failed(.other))?.title, .pending(.replyFailedNotice))
        XCTAssertEqual(P.replyNotice(.failed(.rateLimited))?.title, .pinned(.rateLimited))
    }

    func testCanSendReply() {
        func send(_ text: String = "hi", phase: P.ReplyPhase = .idle, granted: Bool = true, online: Bool = true,
                  live: Bool = true, max: Int = 8) -> Bool {
            P.canSendReply(text: text, phase: phase, replyGranted: granted, online: online, detailLive: live,
                           maxUTF8Bytes: max)
        }
        XCTAssertTrue(send())
        XCTAssertFalse(send("   "))
        XCTAssertFalse(send("123456789"))
        XCTAssertFalse(send("ééééé"))
        XCTAssertFalse(send(phase: .sending))
        XCTAssertFalse(send(phase: .actionOutcomeUnknown))
        XCTAssertTrue(send(phase: .failed(.other)))
        XCTAssertTrue(send(phase: .queued))
        XCTAssertFalse(send(granted: false))
        XCTAssertFalse(send(online: false))
        XCTAssertFalse(send(live: false))
    }

    // MARK: - D-3 drafts

    func testDraftsClearOnEveryD3Transition() {
        let base = P.DraftContext(isOffline: false, inBackground: false, hostID: "h1", threadID: "t1", detail: .live)
        func ctx(offline: Bool = false, background: Bool = false, host: String? = "h1", thread: String? = "t1",
                 detail: P.DetailPhase = .live) -> P.DraftContext {
            P.DraftContext(isOffline: offline, inBackground: background, hostID: host, threadID: thread,
                           detail: detail)
        }
        XCTAssertFalse(P.mustClearDrafts(from: base, to: base))
        // 90-second expiry (`.refreshing`) and any loss of verified `.live` detail MUST wipe drafts!
        XCTAssertTrue(P.mustClearDrafts(from: base, to: ctx(detail: .refreshing)))
        XCTAssertTrue(P.mustClearDrafts(from: base, to: ctx(detail: .loading)))
        XCTAssertTrue(P.mustClearDrafts(from: base, to: ctx(detail: .idle)))
        XCTAssertTrue(P.mustClearDrafts(from: base, to: ctx(offline: true)))
        XCTAssertTrue(P.mustClearDrafts(from: base, to: ctx(background: true)))
        XCTAssertTrue(P.mustClearDrafts(from: base, to: ctx(host: "h2")))
        XCTAssertTrue(P.mustClearDrafts(from: base, to: ctx(thread: "t2")))
        XCTAssertTrue(P.mustClearDrafts(from: base, to: ctx(host: nil, thread: nil)))
        for phase: P.DetailPhase in [.refreshing, .offline, .denied, .withdrawn, .replaced, .unavailable] {
            XCTAssertTrue(P.mustClearDrafts(from: base, to: ctx(detail: phase)), "\(phase)")
            XCTAssertTrue(P.wipesDrafts(phase))
        }
        for phase: P.DetailPhase in [.idle, .loading, .live] {
            XCTAssertFalse(P.wipesDrafts(phase), "\(phase)")
        }
    }

    func testReplyWipeClearsPreservedDraft() {
        XCTAssertTrue(P.replyWipeClearsDraft(previous: .failed(.other), current: .idle))
        XCTAssertFalse(P.replyWipeClearsDraft(previous: .sending, current: .idle))
        XCTAssertFalse(P.replyWipeClearsDraft(previous: .failed(.other), current: .sending))
    }

    // MARK: - Accessibility

    func testAccessibilityIdentifiersAreWorkScoped() {
        let ids = [
            P.AccessibilityID.root, P.AccessibilityID.search, P.AccessibilityID.filter, P.AccessibilityID.hosts,
            P.AccessibilityID.list, P.AccessibilityID.detail, P.AccessibilityID.composerSend,
            P.AccessibilityID.pairingCode, P.AccessibilityID.host("h1"), P.AccessibilityID.group(.needsYou),
            P.AccessibilityID.row("t1"), P.AccessibilityID.item("i1"), P.AccessibilityID.approvalAllow("r1"),
            P.AccessibilityID.approvalDeny("r1"), P.AccessibilityID.question("q1"),
            P.AccessibilityID.statusFilter(.failed),
        ]
        XCTAssertTrue(ids.allSatisfy { $0.hasPrefix("work.") })
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertEqual(P.AccessibilityID.group(.needsYou), "work.group.needsYou")
    }
}
