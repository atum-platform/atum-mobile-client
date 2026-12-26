import AtumChat
import AtumDesign
import XCTest

final class ChatCopyContractTests: XCTestCase {
    func testStructuredTurnStatusKeysResolveInEveryPinnedLocale() throws {
        let copy = try AtumCopy()
        let statuses = ChatProgressPresentation.Activity.allCases.map(ChatProgressPresentation.toolActivity)
            + [.heartbeat(minutes: 1), .heartbeat(minutes: 4), .approvalWait]
        let failureKey = try XCTUnwrap(ChatTurnStatus.failed.noticeCopyKey)
        for locale in copy.locales {
            XCTAssertFalse(try copy.text(failureKey, locale: locale).isEmpty)
            for status in statuses {
                let args: [AtumCopy.Argument] = status.minutes.map { [.number(Int64($0))] } ?? []
                let value = try copy.text(status.exportKey, locale: locale, arguments: args)
                XCTAssertFalse(value.isEmpty)
                if let minutes = status.minutes { XCTAssertTrue(value.contains(String(minutes))) }
            }
        }
    }

    func testEveryChatKeyResolvesInEveryPinnedLocaleWithItsArguments() throws {
        let copy = try AtumCopy()
        for locale in ["en", "vi", "ja", "zh", "zh-Hant"] {
            for key in ChatCopyKey.allCases {
                XCTAssertNoThrow(try copy.text(key.rawValue, locale: locale, arguments: arguments(for: key)),
                                 "\(locale) \(key.rawValue)")
            }
        }
    }

    /// HC-2: a report word the export does not carry yet reads its exported
    /// stand-in; once the copy worker's key is pinned it must resolve itself.
    func testEveryPendingReportKeyResolvesOrFallsBackInEveryLocale() throws {
        let copy = try AtumCopy()
        for locale in ["en", "vi", "ja", "zh", "zh-Hant"] {
            for key in ReportPendingCopy.allCases {
                if copy.contains(key.rawValue) {
                    XCTAssertNoThrow(try copy.text(key.rawValue, locale: locale), "\(locale) \(key.rawValue)")
                } else {
                    XCTAssertNoThrow(try copy.text(key.fallback.rawValue, locale: locale),
                                     "\(locale) \(key.fallback.rawValue)")
                }
            }
        }
    }

    /// S3: every room notification menu key is pinned in the design export.
    func testEveryNotificationMenuKeyResolvesInEveryLocale() throws {
        let copy = try AtumCopy()
        for locale in ["en", "vi", "ja", "zh", "zh-Hant"] {
            for key in ChatNotificationCopyKey.allCases {
                let value = try copy.text(key.rawValue, locale: locale)
                XCTAssertFalse(value.isEmpty, "\(locale) \(key.rawValue)")
            }
        }
        XCTAssertEqual(try copy.text(ChatNotificationCopyKey.modeMentions.rawValue, locale: "en"),
                       "Mentions & keywords")
        XCTAssertEqual(try copy.text(ChatNotificationCopyKey.modeOff.rawValue, locale: "vi"), "Tắt")
    }

    /// Wave 7 (W3-08/W3-09): retired pending-copy keys resolve directly from
    /// the pinned design export across all five locales.
    func testRetiredPendingCopyKeysResolveInEveryPinnedLocale() throws {
        let copy = try AtumCopy()
        let locales = ["en", "vi", "ja", "zh", "zh-Hant"]
        for locale in locales {
            for key in AssistantRoutinePendingCopy.Key.allCases {
                let args: [AtumCopy.Argument] = (copy.parameterKinds(key.exportKey) ?? []).map {
                    $0 == "number" ? .number(2) : .text("Mai")
                }
                XCTAssertFalse(try copy.text(key.exportKey, locale: locale, arguments: args).isEmpty,
                               "\(locale) \(key.exportKey)")
            }
            for count: Int64 in [0, 1, 3] {
                XCTAssertFalse(
                    try copy.text("src.matrix.assistant-card.copy.assistantCardCopies.routineCount",
                                  locale: locale, arguments: [.number(count)]).isEmpty,
                    "\(locale) routineCount(\(count))"
                )
            }
            for key in AssistantRoutinePolishCopy.Key.allCases {
                let args: [AtumCopy.Argument] = (copy.parameterKinds(key.exportKey) ?? []).map {
                    $0 == "number" ? .number(5) : .text("8:30")
                }
                XCTAssertFalse(try copy.text(key.exportKey, locale: locale, arguments: args).isEmpty,
                               "\(locale) \(key.exportKey)")
            }
            for key in AssistantShellPendingCopy.Key.allCases {
                let args: [AtumCopy.Argument] = (copy.parameterKinds(key.exportKey) ?? []).map {
                    $0 == "number" ? .number(1) : .text("Mai")
                }
                XCTAssertFalse(try copy.text(key.exportKey, locale: locale, arguments: args).isEmpty,
                               "\(locale) \(key.exportKey)")
            }
            for key in AgentHomePendingCopy.Key.allCases {
                guard let exportKey = AgentHomePendingCopy.exportKey(key) else { continue }
                let args: [AtumCopy.Argument] = (copy.parameterKinds(exportKey) ?? []).map {
                    $0 == "number" ? .number(1) : .text("10:00")
                }
                XCTAssertFalse(try copy.text(exportKey, locale: locale, arguments: args).isEmpty,
                               "\(locale) \(exportKey)")
            }
            XCTAssertFalse(try copy.text("src.matrix.thread-copy.copy.allThreads", locale: locale).isEmpty, locale)
            XCTAssertFalse(try copy.text("shared.matrix-company-copy.copy.joinInvitation",
                                         locale: locale, arguments: [.text("Lan"), .text("Anka")]).isEmpty, locale)
        }
    }

    /// REQ-2026-12-06-04 Slice 2: the chat drop overlay's words resolve from
    /// the export once it is pinned, and until then from the phone's pending
    /// table, in every pinned locale.
    func testEveryDropOverlayKeyResolvesOrIsPendingInEveryLocale() throws {
        let copy = try AtumCopy()
        for locale in ["en", "vi", "ja", "zh", "zh-Hant"] {
            for key in MediaDropPendingCopy.Key.allCases {
                if copy.contains(key.exportKey) {
                    XCTAssertNoThrow(try copy.text(key.exportKey, locale: locale), "\(locale) \(key.exportKey)")
                } else {
                    let value = MediaDropPendingCopy.text(key, locale: locale)
                    XCTAssertFalse(value.isEmpty, "\(locale) \(key.exportKey)")
                    XCTAssertNotEqual(value, key.rawValue, "\(locale) \(key.exportKey)")
                }
            }
        }
    }

    /// HC-3/HC-5: Home's working words and Start chat's find, no-match and
    /// member-count words resolve in every pinned locale.
    func testHomeWave2KeysResolveInEveryPinnedLocale() throws {
        let copy = try AtumCopy()
        let keys: [(String, [AtumCopy.Argument])] = [
            ("src.matrix.working-copy.copies.working", [.text("Lan")]),
            ("src.matrix.roster-create-copy.copies.findOnAtum", [.text("lan")]),
            ("src.matrix.roster-create-copy.copies.noMatches", []),
            ("src.matrix.roster-create-copy.copies.noMatchesHint", []),
            ("src.matrix.roster-create-copy.copies.members", [.number(1)]),
            ("src.matrix.roster-create-copy.copies.members", [.number(4)]),
        ]
        for locale in ["en", "vi", "ja", "zh", "zh-Hant"] {
            for (key, arguments) in keys {
                XCTAssertNoThrow(try copy.text(key, locale: locale, arguments: arguments), "\(locale) \(key)")
            }
        }
        XCTAssertEqual(try copy.text("src.matrix.roster-create-copy.copies.members", locale: "en",
                                     arguments: [.number(1)]), "1 member")
        XCTAssertEqual(try copy.text("src.matrix.working-copy.copies.working", locale: "en",
                                     arguments: [.text("Lan")]), "Lan is working")
    }

    private func arguments(for key: ChatCopyKey) -> [AtumCopy.Argument] {
        switch key {
        case .seenBy, .newMessages, .mediaPhotoNumber, .mediaRemovePhoto,
             .mediaUploadProgress, .mediaTooLargeSome, .mediaTooMany:
            [.number(2)]
        case .typingOne, .typingSome, .composerPlaceholder, .replyingTo,
             .reactWith, .deleteMessageAssistantNote, .deleteBotChatBody,
             .removeFile, .appBotOpen, .appBotContinueSetupBody,
             .appBotContinueRouteBody, .appBotRoomFailed,
             .appBotNoticeNeedsSetup, .appBotNoticeNeedsIntake,
             .appBotNoticeAllowanceExhausted, .appBotNoticeUnverifiedSender,
             .appBotNoticeLinkPending, .appBotNoticeBusy,
             .appBotNoticeUnavailable, .appBotNoticeTimeout,
             .appBotNoticeOutcomeUnknown, .appBotNoticeMissedOffline,
             .appBotNoticeSentBeforeLink, .appBotNoticeUnsupported,
             .appBotNoticeTooLong, .appBotNoticeCannotRead,
             .appBotNoticeJoined:
            [.text("Lan")]
        case .infoMemberCount:
            [.number(3)]
        case .searchResult, .searchSearching, .searchSearched:
            [.number(2), .number(5)]
        case .incomingAnnouncement:
            [.text("Lan"), .text("xin chào")]
        default:
            []
        }
    }

    /// Chat parity S4/S5 (ML1 UI): the group thread and shared pin words read
    /// exported keys in every pinned locale.
    func testGroupThreadAndPinKeysResolveInEveryPinnedLocale() throws {
        let copy = try AtumCopy()
        let pinned = "src.matrix.mobile-copy.mobileScreensCopy.teamSpace.pinned."
        let keys: [(String, [AtumCopy.Argument])] = [
            ("src.matrix.thread-copy.copy.replyInThread", []),
            ("src.matrix.thread-copy.copy.threads", []),
            ("src.matrix.thread-copy.copy.follow", []),
            ("src.matrix.thread-copy.copy.unfollow", []),
            ("src.matrix.thread-copy.copy.unread", []),
            ("src.matrix.thread-copy.copy.noThreads", []),
            ("src.matrix.thread-copy.copy.threadUnavailable", []),
            ("src.matrix.thread-copy.copy.replies", [.number(1)]),
            ("src.matrix.thread-copy.copy.replies", [.number(3)]),
            ("src.matrix.chat-copy.copies.pin", []),
            ("src.matrix.chat-copy.copies.unpin", []),
            ("src.matrix.chat-copy.copies.errorGeneric", []),
            ("src.matrix.person-info-copy.copy.tryAgain", []),
            (pinned + "pinnedMessages", []),
            (pinned + "noPinnedMessages", []),
            (pinned + "pinnedMessageUnavailable", []),
            (pinned + "unpinMessage", []),
            (pinned + "showPinnedMessage", []),
            (pinned + "pinnedMessageCount", [.number(2)]),
        ]
        for locale in ["en", "vi", "ja", "zh", "zh-Hant"] {
            for (key, arguments) in keys {
                XCTAssertNoThrow(try copy.text(key, locale: locale, arguments: arguments), "\(locale) \(key)")
            }
        }
        XCTAssertEqual(try copy.text("src.matrix.thread-copy.copy.replies", locale: "en", arguments: [.number(3)]),
                       "3 replies")
    }

    /// Chat parity ML6 UI (`ChatActionsCopy`): the forward picker and the
    /// link card read exported desktop `chat-copy` keys in every pinned
    /// locale, with desktop's English.
    func testChatActionKeysResolveInEveryPinnedLocale() throws {
        let copy = try AtumCopy()
        let chat = "src.matrix.chat-copy.copies."
        let keys: [(String, [AtumCopy.Argument], String)] = [
            ("forward", [], "Forward"),
            ("forwardTitle", [], "Forward message"),
            ("forwardSearch", [], "Search chats"),
            ("forwardSend", [], "Send"),
            ("forwardSendTo", [.text("Lan")], "Send to Lan"),
            ("forwardEmpty", [], "No chats found"),
            ("forwardTeamOnly", [.text("Acme")], "Only Acme chats and your assistants"),
            ("forwardEncryptedOnly", [], "This file can go only to encrypted chats"),
            ("sent", [], "Sent"),
            ("retry", [], "Retry"),
            ("errorGeneric", [], "That didn’t work. Try again."),
            ("hideLinkPreview", [], "Hide preview"),
        ]
        for locale in ["en", "vi", "ja", "zh", "zh-Hant"] {
            for (key, arguments, _) in keys {
                XCTAssertNoThrow(try copy.text(chat + key, locale: locale, arguments: arguments), "\(locale) \(key)")
            }
        }
        for (key, arguments, english) in keys {
            XCTAssertEqual(try copy.text(chat + key, locale: "en", arguments: arguments), english, key)
        }
    }

    func testSearchKeysResolveInEveryPinnedLocale() throws {
        let copy = try AtumCopy()
        for locale in copy.locales {
            for key in ChatSearchCopyKey.allCases {
                let arguments: [[AtumCopy.Argument]]
                switch key {
                case .searched, .skipped, .phoneDeviceChats:
                    arguments = [[.number(0)], [.number(1)], [.number(3)]]
                case .phoneEarliestMatch:
                    arguments = [[.text("12 Oct")]]
                default:
                    arguments = [[]]
                }
                for input in arguments {
                    XCTAssertFalse(try copy.text(key.rawValue, locale: locale, arguments: input).isEmpty,
                                   "\(locale) \(key)")
                }
            }
        }
    }

    func testSearchCoverageUsesThePinnedWordsAndArguments() throws {
        let copy = try AtumCopy()
        func coverage(_ line: ChatSearchCoverageLine) throws -> String {
            try line.text(word: { key, words in
                let arguments: [AtumCopy.Argument] = try words.map { word in
                    switch key {
                    case .searched, .skipped, .phoneDeviceChats:
                        return .number(try XCTUnwrap(Int64(word)))
                    default:
                        return .text(word)
                    }
                }
                return try copy.text(key.rawValue, locale: "en", arguments: arguments)
            }, day: { _ in "12 Oct" })
        }

        XCTAssertEqual(try coverage(.plain(searched: 42, privateSkipped: 3, partial: true)),
                       "Searched 42 chats · 3 private not searched · Partial results")
        XCTAssertEqual(try coverage(.plain(searched: 1, privateSkipped: 0, partial: false)), "Searched 1 chat")
        XCTAssertEqual(try coverage(.plain(searched: 0, privateSkipped: 0, partial: false)), "Searched 0 chats")
        XCTAssertEqual(try coverage(.device(privateChats: 3, earliestMatch: 1_700_000_000_000, partial: false)),
                       "3 private chats on this device · earliest match 12 Oct · older messages may not be indexed yet")
        XCTAssertEqual(try coverage(.device(privateChats: 1, earliestMatch: nil, partial: false)),
                       "1 private chat on this device · older messages may not be indexed yet")
    }

    func testPhoneTrustKeysResolveInEveryPinnedLocale() throws {
        let copy = try AtumCopy()
        for locale in copy.locales {
            for key in PhoneTrustCopyKey.allCases {
                let arguments: [AtumCopy.Argument]
                switch key {
                case .incomingBody: arguments = [.text("Lan’s iPhone")]
                case .incomingBodyUnnamed: arguments = [.text("")]
                default: arguments = []
                }
                let value = try copy.text(key.rawValue, locale: locale, arguments: arguments)
                XCTAssertFalse(value.isEmpty, "\(locale) \(key)")
                if key == .incomingBody { XCTAssertTrue(value.contains("Lan’s iPhone"), locale) }
                if locale == "en" { XCTAssertFalse(value.contains("Mac"), "\(key) names a device") }
            }
        }
        XCTAssertEqual(try copy.text(PhoneTrustCopyKey.incomingBodyUnnamed.rawValue, locale: "en", arguments: [.text("")]),
                       "Your other device asked to compare emoji with this iPhone.")
    }

    func testRoomUpgradeKeysResolveInEveryPinnedLocale() throws {
        let copy = try AtumCopy()
        for locale in copy.locales {
            for key in RoomUpgradeCopyKey.allCases {
                XCTAssertFalse(try copy.text(key.rawValue, locale: locale).isEmpty, "\(locale) \(key)")
            }
        }
        XCTAssertEqual(try copy.text(RoomUpgradeCopyKey.moved.rawValue, locale: "en"), "This chat moved to a new room.")
        XCTAssertEqual(try copy.text(RoomUpgradeCopyKey.join.rawValue, locale: "en"), "Join new room")
        XCTAssertEqual(try copy.text(RoomUpgradeCopyKey.earlier.rawValue, locale: "vi"), "Xem tin nhắn trước đó")
        XCTAssertEqual(try copy.text(RoomUpgradeCopyKey.unavailable.rawValue, locale: "en"),
                       "The new room isn’t available. Earlier messages stay here.")
    }
}
