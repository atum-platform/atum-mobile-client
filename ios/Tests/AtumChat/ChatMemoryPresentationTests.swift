import XCTest
@testable import AtumChat

/// REQ-AGENT-INCOGNITO-01 C2b: the locked five-locale copy
/// (`copy-chat-memory-v1-20261213.md`) and the pure presentation mapping.
final class ChatMemoryPresentationTests: XCTestCase {
    typealias P = ChatMemoryPresentation
    typealias Copy = ChatMemoryPendingCopy

    // MARK: - Copy table

    func testAll113KeysHaveAllFiveLocalesAsNonEmptyNFCStrings() {
        XCTAssertEqual(Copy.locales, ["en", "vi", "ja", "zh", "zh-Hant"])
        XCTAssertEqual(Copy.Key.allCases.count, 113)
        XCTAssertEqual(Set(Copy.tables.keys), Set(Copy.locales))
        var strings = 0
        for locale in Copy.locales {
            let table = Copy.tables[locale] ?? [:]
            XCTAssertEqual(table.count, 113, locale)
            for key in Copy.Key.allCases {
                let value = table[key] ?? ""
                XCTAssertFalse(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(locale) \(key)")
                XCTAssertEqual(Array(value.unicodeScalars),
                               Array(value.precomposedStringWithCanonicalMapping.unicodeScalars),
                               "\(locale) \(key) is not NFC")
                XCTAssertEqual(value, value.trimmingCharacters(in: .whitespacesAndNewlines), "\(locale) \(key)")
                strings += 1
            }
        }
        XCTAssertEqual(strings, 565)
    }

    func testExportKeysUseTheSharedPrefix() {
        XCTAssertEqual(Copy.Key.menuPauseAction.exportKey, "src.matrix.chat-memory-copy.copies.menuPauseAction")
        XCTAssertEqual(Copy.Key.stateOffResumedSubtitle.exportKey,
                       "src.matrix.chat-memory-copy.copies.stateOffResumedSubtitle")
        XCTAssertEqual(Set(Copy.Key.allCases.map(\.exportKey)).count, 113)
        for key in Copy.Key.allCases {
            XCTAssertTrue(key.exportKey.hasPrefix(Copy.Key.namespace), "\(key)")
        }
    }

    func testLockedStringsVerbatim() {
        XCTAssertEqual(Copy.text(.menuPauseAction, locale: "en"), "Pause memory")
        XCTAssertEqual(Copy.text(.badgeActive, locale: "vi"), "Đã tạm dừng ghi nhớ")
        XCTAssertEqual(Copy.text(.badgeActive, locale: "ja"), "記憶を一時停止中")
        XCTAssertEqual(Copy.text(.badgeActive, locale: "zh"), "记忆已暂停")
        XCTAssertEqual(Copy.text(.badgeActive, locale: "zh-Hant"), "記憶已暫停")
        XCTAssertEqual(Copy.text(.turnOffWarning, locale: "en"),
                       "As soon as you start turning this off, new messages may be saved.")
        XCTAssertEqual(Copy.text(.infoBulletTranscriptStays, locale: "zh-Hant"),
                       "對話本身會保留在「對話」中，直到你將其刪除。")
        XCTAssertEqual(Copy.text(.sendHeldUnknownBody, locale: "en"),
                       "Couldn’t check whether memory is paused for this chat, so your message hasn’t been sent yet. Check your connection and retry the check.")
    }

    func testVoiceRules() {
        for locale in Copy.locales {
            for key in Copy.Key.allCases {
                let value = Copy.template(key, locale: locale)
                XCTAssertFalse(value.contains("!") || value.contains("！"), "\(locale) \(key)")
                XCTAssertFalse(value.contains("{") || value.contains("}"), "\(locale) \(key): no ICU braces")
                if locale == "en" {
                    XCTAssertFalse(value.lowercased().contains("please"), "\(key)")
                    XCTAssertFalse(value.contains("'"), "\(key): curly apostrophes only")
                    XCTAssertFalse(value.contains("..."), "\(key): ellipsis character only")
                }
            }
        }
    }

    func testZeroForbiddenTermsInAnyLocale() {
        for locale in Copy.locales {
            XCTAssertFalse((Copy.forbiddenTerms[locale] ?? []).isEmpty, locale)
            for key in Copy.Key.allCases {
                XCTAssertEqual(Copy.forbiddenTerms(in: Copy.template(key, locale: locale), locale: locale), [],
                               "\(locale) \(key)")
            }
        }
        // English matches across every locale too (no borrowed English words).
        for locale in Copy.locales {
            for key in Copy.Key.allCases {
                XCTAssertEqual(Copy.forbiddenTerms(in: Copy.template(key, locale: locale), locale: "en"), [],
                               "\(locale) \(key)")
            }
        }
        // The matcher itself.
        XCTAssertEqual(Copy.forbiddenTerms(in: "Go Incognito", locale: "en"), ["incognito"])
        XCTAssertEqual(Copy.forbiddenTerms(in: "It is not stored.", locale: "en"), ["not stored"])
        XCTAssertEqual(Copy.forbiddenTerms(in: "privately", locale: "en"), [])
        XCTAssertEqual(Copy.forbiddenTerms(in: "Chế độ ẩn danh", locale: "vi"), ["ẩn danh", "ẩn"])
        XCTAssertEqual(Copy.forbiddenTerms(in: "tiêu chuẩn", locale: "vi"), [], "ẩn inside a word is not the word")
        XCTAssertEqual(Copy.forbiddenTerms(in: "シークレットモード", locale: "ja"), ["シークレット"])
        XCTAssertEqual(Copy.forbiddenTerms(in: "无痕模式", locale: "zh-Hans"), ["无痕"])
        XCTAssertEqual(Copy.forbiddenTerms(in: "加密", locale: "zh_TW"), ["加密"])
    }

    func testNoTechnicalJargonInEnglish() {
        // Wire and implementation words. Plain English such as "be confirmed"
        // or "Resuming memory…" is the lock's own wording, not a state token.
        let jargon = ["api", "http", "get", "put", "400", "401", "403", "409", "422", "503", "sql", "matrix",
                      "roomid", "generation", "epoch", "token", "cursor", "cache", "binding", "placement",
                      "runtime", "incarnation", "tombstone", "tombstoned", "endpoint", "payload", "reconciling",
                      "purged", "excluded", "ineligible", "gbrain", "hermes", "synapse", "mas", "uuid"]
        for key in Copy.Key.allCases {
            let words = Copy.template(key, locale: "en").lowercased()
                .components(separatedBy: CharacterSet.letters.union(.decimalDigits).inverted)
            for term in jargon {
                XCTAssertFalse(words.contains(term), "\(key) says \(term)")
            }
        }
    }

    // MARK: - Positional arguments

    func testOnlyTheResumedSubtitleTakesAnArgumentAndEveryLocaleCarriesItOnce() {
        for key in Copy.Key.allCases {
            XCTAssertEqual(key.argumentKinds, key == .stateOffResumedSubtitle ? [.text] : [], "\(key)")
            for locale in Copy.locales {
                let value = Copy.template(key, locale: locale)
                XCTAssertEqual(value.components(separatedBy: "%1$@").count - 1,
                               key == .stateOffResumedSubtitle ? 1 : 0, "\(locale) \(key)")
                XCTAssertFalse(value.contains("%@") || value.contains("%2$") || value.contains("%d"),
                               "\(locale) \(key)")
            }
        }
    }

    func testEveryParameterizedKeyFormatsInEveryLocale() {
        let time = "14:05"
        for key in Copy.Key.allCases where !key.argumentKinds.isEmpty {
            for locale in Copy.locales {
                let arguments: [Copy.Argument] = key.argumentKinds.map { kind in
                    kind == .text ? .text(time) : .number(7)
                }
                let filled = Copy.text(key, locale: locale, arguments: arguments)
                XCTAssertFalse(filled.contains("%"), "\(locale) \(key)")
                XCTAssertTrue(filled.contains(time), "\(locale) \(key)")
            }
        }
        XCTAssertEqual(Copy.text(.stateOffResumedSubtitle, locale: "en", arguments: [.text("2:05 PM")]),
                       "Memory resumed. Messages sent after 2:05 PM can be saved; earlier messages stay out of memory.")
        XCTAssertEqual(Copy.text(.stateOffResumedSubtitle, locale: "zh", arguments: [.text("14:05")]),
                       "记忆已恢复。14:05 之后发送的消息可能会被保存，此前的消息仍不会进入记忆。")
    }

    func testFormatterIsSinglePassAndPositional() {
        XCTAssertEqual(Copy.format("%2$@ then %1$@", arguments: [.text("a"), .text("b")]), "b then a")
        XCTAssertEqual(Copy.format("%1$lld items", arguments: [.number(3)]), "3 items")
        XCTAssertEqual(Copy.format("%1$@", arguments: [.text("%1$@ %2$@")]), "%1$@ %2$@", "never rescanned")
        XCTAssertEqual(Copy.format("100%% sure", arguments: []), "100% sure")
        XCTAssertEqual(Copy.format("%1$@ missing", arguments: []), "%1$@ missing", "a missing argument stays visible")
        XCTAssertEqual(Copy.format("%1$lld", arguments: [.text("x")]), "%1$lld", "a wrong kind stays visible")
        XCTAssertEqual(Copy.format("50% off", arguments: []), "50% off")
        XCTAssertEqual(Copy.format("trailing %", arguments: []), "trailing %")
    }

    func testLocaleSpellingsAndExportPrecedence() {
        XCTAssertEqual(Copy.text(.menuPauseAction, locale: "zh_TW"), "暫停記憶")
        XCTAssertEqual(Copy.text(.menuPauseAction, locale: "zh-Hant-HK"), "暫停記憶")
        XCTAssertEqual(Copy.text(.menuPauseAction, locale: "zh-Hans"), "暂停记忆")
        XCTAssertEqual(Copy.text(.menuPauseAction, locale: "vi-VN"), "Tạm dừng ghi nhớ")
        XCTAssertEqual(Copy.text(.menuPauseAction, locale: "ko"), "Pause memory")

        var asked: [String] = []
        let pinned = Copy.text(.menuPauseAction, locale: "en") { exportKey, _ in
            asked.append(exportKey)
            return "Pinned"
        }
        XCTAssertEqual(pinned, "Pinned")
        XCTAssertEqual(asked, ["src.matrix.chat-memory-copy.copies.menuPauseAction"])
        XCTAssertEqual(Copy.text(.menuPauseAction, locale: "en") { _, _ in nil }, "Pause memory")
        XCTAssertEqual(Copy.text(.menuPauseAction, locale: "en") { _, _ in "" }, "Pause memory")
        let resumed = Copy.text(.stateOffResumedSubtitle, locale: "en", arguments: [.text("9:00")]) { _, arguments in
            arguments == [.text("9:00")] ? "Pinned 9:00" : nil
        }
        XCTAssertEqual(resumed, "Pinned 9:00")
    }

    // MARK: - Badge

    private func snapshot(eligible: Bool = true, state: P.RoomState = .excluded,
                          enforcement: P.Enforcement = .confirmed, enforced: Bool = true,
                          resumedAtMs: Int64? = nil, kb: P.KnowledgeBase = .none) -> P.Snapshot {
        P.Snapshot(roomID: "!room:atum.test", eligible: eligible, state: state, enforcement: enforcement,
                   capabilityEnforced: enforced, generation: 4, resumedAtMs: resumedAtMs, knowledgeBase: kb)
    }

    func testBadgeRequiresAllFourPartsAndOnDisplay() {
        XCTAssertTrue(P.showsProtectedBadge(P.Input(displayState: .on, snapshot: snapshot())))
        for eligible in [true, false] {
            for state in P.RoomState.allCases {
                for enforcement in P.Enforcement.allCases {
                    for enforced in [true, false] {
                        let shot = snapshot(eligible: eligible, state: state, enforcement: enforcement,
                                            enforced: enforced)
                        let expected = eligible && state == .excluded && enforcement == .confirmed && enforced
                        XCTAssertEqual(shot.meetsProtectedBadgeRule, expected)
                        XCTAssertEqual(P.showsProtectedBadge(P.Input(displayState: .on, snapshot: shot)), expected,
                                       "\(eligible) \(state) \(enforcement) \(enforced)")
                    }
                }
            }
        }
        XCTAssertFalse(P.showsProtectedBadge(P.Input(displayState: .on, snapshot: nil)))
    }

    func testBadgeDropsAtPhaseOneOfTurningOffAndWhileAnyToggleIsInFlight() {
        // Phase 1 of OFF: the room is `resuming`; even a stale excluded snapshot cannot show it.
        XCTAssertFalse(P.showsProtectedBadge(P.Input(displayState: .turningOff, snapshot: snapshot())))
        XCTAssertFalse(P.showsProtectedBadge(P.Input(displayState: .turningOff, snapshot: snapshot(state: .resuming))))
        XCTAssertFalse(P.showsProtectedBadge(P.Input(displayState: .on, snapshot: snapshot(), inFlightTurningOn: false)))
        XCTAssertFalse(P.showsProtectedBadge(P.Input(displayState: .on, snapshot: snapshot(), inFlightTurningOn: true)))
        for state in [P.DisplayState.unknown, .off, .turningOn, .refused, .ineligible(nil)] {
            XCTAssertFalse(P.showsProtectedBadge(P.Input(displayState: state, snapshot: snapshot())), "\(state)")
        }
    }

    // MARK: - Display states

    func testAllSevenDisplayStatesMapDeterministically() {
        let expected: [(P.DisplayState, String, P.Key, P.Key, P.Key, Bool, Bool)] = [
            (.unknown, "unknown", .badgeStatusUnknown, .stateUnknownTitle, .stateUnknownSubtitle, false, false),
            (.off, "off", .stateOffTitle, .stateOffTitle, .stateOffSubtitle, false, true),
            (.turningOn, "turning_on", .badgeTurningOn, .stateTurningOnTitle, .stateTurningOnSubtitle, false, false),
            (.on, "on", .badgeActive, .stateOnTitle, .stateOnSubtitle, true, true),
            (.turningOff, "turning_off", .badgeTurningOff, .stateTurningOffTitle, .stateTurningOffSubtitle, false, false),
            (.refused, "refused", .badgeNotEnforced, .stateRefusedTitle, .stateRefusedSubtitle, false, false),
            (.ineligible(.companyRoom), "ineligible", .stateIneligibleTitle, .stateIneligibleTitle,
             .stateIneligibleSubtitle, false, false),
        ]
        XCTAssertEqual(Set(expected.map { $0.1 }).count, 7)
        for (state, token, chip, title, subtitle, isOn, enabled) in expected {
            let input = P.Input(displayState: state, snapshot: state == .on ? snapshot() : nil)
            let status = P.status(input)
            XCTAssertEqual(state.wireToken, token)
            XCTAssertEqual(status.chip, chip, token)
            XCTAssertEqual(status.title, title, token)
            XCTAssertEqual(status.subtitle, subtitle, token)
            XCTAssertEqual(status.toggle.isOn, isOn, token)
            XCTAssertEqual(status.toggle.isEnabled, enabled, token)
            XCTAssertEqual(status.toggle.accessibilityHint,
                           isOn ? .toggleAccessibilityHintOn : .toggleAccessibilityHintOff, token)
            XCTAssertEqual(status, P.status(input), "deterministic")
        }
    }

    func testTurningStatesAreNeverPresentedAsPaused() {
        for state in [P.DisplayState.turningOn, .turningOff, .unknown, .refused] {
            let status = P.status(P.Input(displayState: state, snapshot: snapshot()))
            XCTAssertNotEqual(status.chip, .badgeActive, "\(state)")
            XCTAssertNotEqual(status.title, .stateOnTitle, "\(state)")
            XCTAssertNotEqual(status.toggle.subtitle, .detailsToggleSubtitleOn, "\(state)")
            XCTAssertFalse(status.toggle.isOn, "\(state)")
            XCTAssertFalse(status.toggle.isEnabled, "\(state)")
            XCTAssertTrue(status.actions.contains(.refreshStatus), "\(state)")
            XCTAssertFalse(status.showsProtectedBadge, "\(state)")
        }
        XCTAssertEqual(P.status(P.Input(displayState: .on, snapshot: snapshot())).toggle.subtitle,
                       .detailsToggleSubtitleOn)
    }

    func testResumedSubtitleOnlyWhenOffWithAResumeTime() {
        let resumed = P.status(P.Input(displayState: .off,
                                       snapshot: snapshot(state: .included, resumedAtMs: 1_765_000_000_000)))
        XCTAssertEqual(resumed.subtitle, .stateOffResumedSubtitle)
        XCTAssertEqual(resumed.resumedAtMs, 1_765_000_000_000)
        let plain = P.status(P.Input(displayState: .off, snapshot: snapshot(state: .included)))
        XCTAssertEqual(plain.subtitle, .stateOffSubtitle)
        XCTAssertNil(plain.resumedAtMs)
        let turningOff = P.status(P.Input(displayState: .turningOff, snapshot: snapshot(resumedAtMs: 5)))
        XCTAssertEqual(turningOff.subtitle, .stateTurningOffSubtitle)
        XCTAssertNil(turningOff.resumedAtMs)
    }

    func testComposerHoldDisablesTheToggleAndOffersRefreshWhenNeeded() {
        let held = P.status(P.Input(displayState: .on, snapshot: snapshot(), inFlightTurningOn: false))
        XCTAssertFalse(held.toggle.isEnabled)
        XCTAssertFalse(held.toggle.isOn)
        XCTAssertEqual(held.title, .stateTurningOffTitle)
        XCTAssertEqual(P.status(P.Input(displayState: .on, snapshot: snapshot(enforced: false))).title,
                       .stateUnknownTitle)
        XCTAssertEqual(P.status(P.Input(displayState: .unknown, snapshot: nil)).actions, [.refreshStatus, .learnMore])
        XCTAssertEqual(P.status(P.Input(displayState: .refused, snapshot: nil)).actions, [.refreshStatus, .learnMore])
        XCTAssertEqual(P.status(P.Input(displayState: .on, snapshot: snapshot())).actions, [.learnMore])
        XCTAssertEqual(P.status(P.Input(displayState: .off, snapshot: nil, hasPendingReplay: true)).actions,
                       [.refreshStatus, .learnMore])
    }

    // MARK: - Knowledge base

    func testKnowledgeBaseLines() {
        XCTAssertNil(P.knowledgeBaseLine(.none))
        XCTAssertEqual(P.knowledgeBaseLine(.reconciling),
                       P.KnowledgeBaseLine(line: .kbStatusReconciling, detail: .kbStatusReconcilingDetail,
                                           accessibility: .kbStatusReconcilingAccessibility))
        XCTAssertEqual(P.knowledgeBaseLine(.purged),
                       P.KnowledgeBaseLine(line: .kbStatusPurged, detail: .kbStatusPurgedDetail,
                                           accessibility: .kbStatusPurgedAccessibility))
        XCTAssertNil(P.status(P.Input(displayState: .on, snapshot: snapshot(kb: .none))).knowledgeBase)
        XCTAssertEqual(P.status(P.Input(displayState: .on, snapshot: snapshot(kb: .reconciling))).knowledgeBase?.line,
                       .kbStatusReconciling)
        XCTAssertEqual(P.status(P.Input(displayState: .off, snapshot: snapshot(state: .included, kb: .purged)))
            .knowledgeBase?.line, .kbStatusPurged)
        XCTAssertEqual(P.KnowledgeBase.allCases.map(\.rawValue), ["none", "reconciling", "purged"])
    }

    // MARK: - Ineligible reasons and errors

    func testAllSevenIneligibleReasonsAndTheFallback() {
        let expected: [P.IneligibleReason: P.Key] = [
            .noVerifiedBinding: .ineligibleNoVerifiedBinding,
            .companyCosRoom: .ineligibleCompanyCosRoom,
            .companyRoom: .ineligibleCompanyRoom,
            .notPersonalAssistantRoom: .ineligibleNotPersonalAssistantRoom,
            .roomTombstoned: .ineligibleRoomTombstoned,
            .controlsRoom: .ineligibleControlsRoom,
            .notJoined: .ineligibleNotJoined,
        ]
        XCTAssertEqual(P.IneligibleReason.allCases.count, 7)
        XCTAssertEqual(Set(P.IneligibleReason.allCases.map(\.rawValue)), [
            "no_verified_binding", "company_cos_room", "company_room", "not_personal_assistant_room",
            "room_tombstoned", "controls_room", "not_joined",
        ])
        for reason in P.IneligibleReason.allCases {
            XCTAssertEqual(P.ineligibleReason(reason), expected[reason])
            XCTAssertEqual(P.status(P.Input(displayState: .ineligible(reason), snapshot: nil)).reason, expected[reason])
        }
        XCTAssertEqual(P.ineligibleReason(nil), .ineligibleFallback)
        XCTAssertNil(P.status(P.Input(displayState: .on, snapshot: snapshot())).reason)
    }

    func testAllSevenErrorCodesAndTheNetworkUnknownNeverSayDidNotApply() {
        let expected: [P.ErrorCode: (P.Key, P.FeedbackAction?)] = [
            .invalid: (.errorInvalid, nil),
            .unauthorized: (.errorUnauthorized, .signInAgain),
            .notOwnerRoom: (.errorNotOwnerRoom, nil),
            .generationConflict: (.errorGenerationConflict, nil),
            .enforcementUnavailable: (.errorEnforcementUnavailable, .refreshStatus),
            .ineligible: (.errorIneligible, nil),
            .unavailable: (.errorUnavailable, .refreshStatus),
            .networkUnknown: (.errorNetworkUnknown, .refreshStatus),
        ]
        XCTAssertEqual(P.ErrorCode.allCases.count, 8)
        for code in P.ErrorCode.allCases {
            let feedback = P.error(code)
            XCTAssertEqual(feedback.message, expected[code]?.0, code.rawValue)
            XCTAssertEqual(feedback.action, expected[code]?.1, code.rawValue)
            XCTAssertFalse(feedback.isConfirmation)
        }
        XCTAssertEqual(P.actionLabel(.refreshStatus), .errorRefreshStatusAction)
        XCTAssertEqual(P.actionLabel(.signInAgain), .errorSignInAgainAction)
        for key in Copy.Key.allCases {
            let english = Copy.template(key, locale: "en").lowercased()
            XCTAssertFalse(english.contains("did not apply") || english.contains("didn’t apply"), "\(key)")
        }
    }

    func testToggleFeedback() {
        XCTAssertEqual(P.feedback(.applied(.on))?.message, .toastPausedConfirmed)
        XCTAssertEqual(P.feedback(.applied(.on))?.isConfirmation, true)
        XCTAssertEqual(P.feedback(.applied(.turningOn))?.message, .toastStillApplying)
        XCTAssertEqual(P.feedback(.applied(.off))?.message, .toastResumedConfirmed)
        XCTAssertNil(P.feedback(.applied(.turningOff)), "the status line already says it")
        XCTAssertEqual(P.feedback(.applied(.refused))?.message, .errorEnforcementUnavailable)
        XCTAssertEqual(P.feedback(.applied(.unknown))?.message, .errorNetworkUnknown)
        XCTAssertEqual(P.feedback(.applied(.ineligible(.notJoined)))?.message, .ineligibleNotJoined)
        XCTAssertEqual(P.feedback(.conflict)?.message, .errorGenerationConflict)
        XCTAssertEqual(P.feedback(.error(.networkUnknown))?.action, .refreshStatus)
        XCTAssertEqual(P.feedback(.ineligible(nil))?.message, .ineligibleFallback)
        XCTAssertNil(P.feedback(.cancelled))
    }

    // MARK: - Sheets and §12 disclosures

    func testInfoSheetCarriesAllSevenDisclosures() {
        XCTAssertEqual(P.disclosures(in: P.infoSheet), Set(P.Disclosure.allCases))
        XCTAssertEqual(P.infoSheet.sections.map(\.heading),
                       [.infoSectionWhenOnHeading, .infoSectionWhatStaysHeading, .infoSectionTimingHeading])
        XCTAssertEqual(P.infoSheet.cancel, .infoCloseAction)
        XCTAssertNil(P.infoSheet.learnMore)
    }

    func testTurnOnAndTurnOffSheetsTogetherCarryAllSevenAndEachLinksTheInfoSheet() {
        let on = P.disclosures(in: P.turnOnSheet)
        let off = P.disclosures(in: P.turnOffSheet)
        XCTAssertEqual(on.union(off), Set(P.Disclosure.allCases))
        XCTAssertTrue(on.isSuperset(of: [.transcriptStays, .earlierSavesStay, .filesAndTasksSaved,
                                         .waitForConfirmation, .wholeChatIncludingThreads]))
        XCTAssertTrue(off.isSuperset(of: [.turningOffEndsProtection, .resumeStartsAgainEarlierStaysOut,
                                          .wholeChatIncludingThreads]))
        XCTAssertEqual(P.turnOffSheet.lead, .turnOffWarning, "D6: protection ends when turning off begins")
        XCTAssertEqual(P.turnOnSheet.learnMore, .detailsLearnMoreAction)
        XCTAssertEqual(P.turnOffSheet.learnMore, .detailsLearnMoreAction)
        XCTAssertEqual(P.turnOnSheet.confirm, .turnOnConfirmAction)
        XCTAssertEqual(P.turnOnSheet.confirming, .turnOnConfirmingAction)
        XCTAssertEqual(P.turnOffSheet.cancel, .turnOffCancelAction)
        XCTAssertEqual(P.turnOnSheet.sections.flatMap(\.bullets).count, 6)
    }

    func testEveryCoverageKeyExistsAndSheetsUseOnlyTheirOwnSection() {
        let sheetKeys = [P.turnOnSheet, P.turnOffSheet, P.infoSheet].flatMap { sheet in
            [sheet.title, sheet.cancel] + [sheet.lead, sheet.confirm, sheet.confirming, sheet.learnMore].compactMap { $0 }
                + sheet.sections.flatMap { [$0.heading].compactMap { $0 } + $0.bullets }
        }
        XCTAssertEqual(Set(sheetKeys).count, sheetKeys.count - 1, "only the How this works link repeats")
        for disclosure in P.Disclosure.allCases {
            XCTAssertFalse(P.keys(for: disclosure).isEmpty)
        }
    }

    // MARK: - Composer and §9.2 send authority

    func testComposerNotices() {
        XCTAssertNil(P.composerNotice(P.Input(displayState: .on, snapshot: snapshot())))
        XCTAssertEqual(P.composerNotice(P.Input(displayState: .turningOn, snapshot: nil, inFlightTurningOn: true)),
                       .holdTurningOn)
        XCTAssertEqual(P.composerNotice(P.Input(displayState: .turningOff, snapshot: nil, inFlightTurningOn: false)),
                       .holdTurningOff)
        XCTAssertEqual(P.ComposerNotice.holdTurningOn.key, .composerHoldTurningOn)
        XCTAssertEqual(P.ComposerNotice.holdTurningOff.key, .composerHoldTurningOff)
        XCTAssertEqual(P.ComposerNotice.checkingStatus.key, .composerCheckingStatus)
        XCTAssertEqual(P.ComposerNotice.staleResend.key, .sendStaleResendNotice)
    }

    func testEveryHoldReasonMapsDeterministically() {
        func dialog(_ reason: P.HoldReason) -> P.HoldDialog? {
            if case let .dialog(dialog) = P.hold(reason) { return dialog }
            return nil
        }
        XCTAssertEqual(P.hold(.toggleInFlight(turningOn: true)), .composer(.holdTurningOn))
        XCTAssertEqual(P.hold(.toggleInFlight(turningOn: false)), .composer(.holdTurningOff))

        let cases: [(P.HoldReason, P.Key, P.Key, P.Key?, [P.HoldAction])] = [
            (.generationChanged(current: 9), .sendHeldChangedPausedAgainTitle, .sendHeldChangedPausedAgainBody, nil,
             [.confirmSendPaused(generation: 9), .cancel]),
            (.included, .sendHeldNoLongerPausedTitle, .sendHeldNoLongerPausedBody, nil,
             [.pauseAgain, .sendWithMemoryOn, .cancel]),
            (.resuming, .sendHeldResumingTitle, .sendHeldResumingBody, nil, [.retryCheck, .cancel]),
            (.capabilityLost, .sendHeldCapabilityLostTitle, .sendHeldCapabilityLostBody, nil,
             [.retryCheck, .sendWithMemoryOn, .cancel]),
            (.ineligible(.roomTombstoned), .sendHeldIneligibleTitle, .sendHeldIneligibleBody, .ineligibleRoomTombstoned,
             [.sendWithMemoryOn, .cancel]),
            (.ineligible(nil), .sendHeldIneligibleTitle, .sendHeldIneligibleBody, .ineligibleFallback,
             [.sendWithMemoryOn, .cancel]),
            (.applying, .stateTurningOnTitle, .stateTurningOnSubtitle, nil, [.retryCheck, .cancel]),
            (.unknown, .sendHeldUnknownTitle, .sendHeldUnknownBody, nil, [.retryCheck, .cancel]),
            (.unavailable, .sendHeldUnknownTitle, .sendHeldUnknownBody, nil, [.retryCheck, .cancel]),
            (.unauthorized, .sendHeldUnknownTitle, .sendHeldUnknownBody, .errorUnauthorized, [.signInAgain, .cancel]),
            (.notOwnerRoom, .sendHeldUnknownTitle, .sendHeldUnknownBody, .errorNotOwnerRoom, [.retryCheck, .cancel]),
            (.accountChanged, .sendHeldUnknownTitle, .sendHeldUnknownBody, nil, [.cancel]),
            (.invalidRoomID, .sendHeldUnknownTitle, .sendHeldUnknownBody, nil, [.cancel]),
            (.invalidIntendedGeneration, .sendHeldUnknownTitle, .sendHeldUnknownBody, nil, [.cancel]),
        ]
        for (reason, title, body, line, actions) in cases {
            guard let held = dialog(reason) else { return XCTFail("\(reason) is not a dialog") }
            XCTAssertEqual(held.title, title, "\(reason)")
            XCTAssertEqual(held.body, body, "\(reason)")
            XCTAssertEqual(held.reason, line, "\(reason)")
            XCTAssertEqual(held.actions, actions, "\(reason)")
            XCTAssertEqual(held.draftNote, .sendHeldDraftKeptNote, "\(reason)")
            XCTAssertEqual(held.actions.last, .cancel, "\(reason)")
            XCTAssertEqual(P.hold(reason), P.hold(reason), "deterministic")
        }
    }

    func testNoHoldEverOffersToSendUnprotectedWhenStatusIsUnknownOrPausedAgain() {
        for reason: P.HoldReason in [.unknown, .unavailable, .unauthorized, .notOwnerRoom, .accountChanged,
                                     .invalidRoomID, .invalidIntendedGeneration, .applying, .resuming,
                                     .generationChanged(current: 3)] {
            guard case let .dialog(held) = P.hold(reason) else { return XCTFail("\(reason)") }
            XCTAssertFalse(held.actions.contains(where: \.sendsWithMemoryOn), "\(reason)")
        }
        // Where it is offered, the lock's body says the owner may send with memory on.
        for reason: P.HoldReason in [.included, .capabilityLost, .ineligible(.notJoined)] {
            guard case let .dialog(held) = P.hold(reason) else { return XCTFail("\(reason)") }
            XCTAssertTrue(held.actions.contains(.sendWithMemoryOn), "\(reason)")
            XCTAssertTrue(Copy.text(held.body, locale: "en").contains("with memory on"), "\(reason)")
        }
    }

    func testHoldActionLabels() {
        XCTAssertEqual(P.HoldAction.confirmSendPaused(generation: 1).label, .sendHeldActionConfirmSendPaused)
        XCTAssertEqual(P.HoldAction.sendWithMemoryOn.label, .sendHeldActionSendUnpaused)
        XCTAssertEqual(P.HoldAction.pauseAgain.label, .sendHeldActionPauseAgain)
        XCTAssertEqual(P.HoldAction.retryCheck.label, .sendHeldActionRetryCheck)
        XCTAssertEqual(P.HoldAction.signInAgain.label, .errorSignInAgainAction)
        XCTAssertEqual(P.HoldAction.cancel.label, .sendHeldActionCancel)
    }
}
