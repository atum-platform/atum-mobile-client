#if DEBUG
import Foundation

extension ScriptedChats {
    static func chatMedia(_ env: ScriptedEnvironment) -> ScriptedScript {
        let name = ScriptedScenario.chatMedia.rawValue
        let context = RoomContext(kind: .group, ownUserID: Cast.me)
        var writer = ScriptedWriter(scenario: name, context: context, calendar: env.calendar)
        let sizes: [(Double?, Double?, String)] = [
            (1600, 900, "landscape"), (900, 1600, "portrait"),
            (1200, 1200, "square"), (nil, nil, "unknown"), (700, 1400, "caption")
        ]
        for (index, value) in sizes.enumerated() {
            writer.add(.image(width: value.0, height: value.1),
                       from: index.isMultiple(of: 2) ? Cast.lan : Cast.me,
                       at: env.ago(minutes: Double(20 - index)),
                       body: value.2 == "caption" ? "Con đường nhỏ sau cơn mưa." : "",
                       media: scriptedMedia(name + ".image." + value.2,
                                            mimetype: "image/jpeg",
                                            filename: value.2 + ".jpg"))
        }
        writer.add(.image(width: 1200, height: 800), from: Cast.lan,
                   at: env.ago(minutes: 1),
                   media: scriptedMedia(name + ".image.fail-once",
                                        mimetype: "image/jpeg", filename: "retry.jpg"))
        return ScriptedScript(name: name, title: "Nhóm thử", context: context,
                              initial: writer.items, names: Cast.names)
    }

    /// `chat.corners` (Polish P7): a 1:1 chat with Huy whose bubbles show
    /// the corner on everything that is not plain text, theirs and mine, so
    /// all of it fits the bottom-anchored first screen: a photo without and
    /// with a caption, a file card with media (the time on its second line)
    /// and my file card without media (the corner on its own row, `surface`
    /// ink), then a deleted message from each side (no fill, so mine takes
    /// the people's ink too). The text kinds are `chat.corners-text`.
    static func chatCorners(_ env: ScriptedEnvironment) -> ScriptedScript {
        let name = ScriptedScenario.chatCorners.rawValue
        let context = RoomContext(kind: .person, ownUserID: Cast.me)
        var writer = ScriptedWriter(scenario: name, context: context, calendar: env.calendar)
        writer.add(.image(width: 1600, height: 900), from: Cast.huy, at: env.ago(minutes: 40),
                   media: scriptedMedia(name + ".photo", mimetype: "image/jpeg", filename: "photo.jpg"))
        writer.add(.image(width: 1600, height: 1000), from: Cast.me, at: env.ago(minutes: 39),
                   body: "Con đường nhỏ sau cơn mưa.",
                   media: scriptedMedia(name + ".caption", mimetype: "image/jpeg", filename: "caption.jpg"))
        writer.add(.file(name: "bao-cao-quy-3.pdf"), from: Cast.huy, at: env.ago(minutes: 38),
                   media: scriptedMedia(name + ".file", mimetype: "application/pdf", filename: "bao-cao-quy-3.pdf"))
        writer.add(.file(name: "ngan-sach.xlsx"), from: Cast.me, at: env.ago(minutes: 37))
        writer.add(.placeholder(.redacted), from: Cast.huy, at: env.ago(minutes: 36))
        writer.add(.placeholder(.redacted), from: Cast.me, at: env.ago(minutes: 35))
        return ScriptedScript(name: name, title: "Huy", context: context,
                              initial: writer.items, names: Cast.names)
    }

    /// `chat.corners-text` (Polish P7 r3): the corner on text bubbles:
    /// "Ok", wrapped Vietnamese, right-to-left Arabic and CJK text, my
    /// edited and Hebrew messages, a failed one (no corner time) and, last,
    /// one still sending.
    static func chatCornersText(_ env: ScriptedEnvironment) -> ScriptedScript {
        let name = ScriptedScenario.chatCornersText.rawValue
        let context = RoomContext(kind: .person, ownUserID: Cast.me)
        var writer = ScriptedWriter(scenario: name, context: context, calendar: env.calendar)
        writer.add(from: Cast.huy, at: env.ago(minutes: 30), body: "Ok")
        writer.add(from: Cast.huy, at: env.ago(minutes: 29),
                   body: "Mình gửi bản báo cáo rồi, bạn xem phần ngân sách giúp mình trước buổi họp nhé.")
        writer.add(from: Cast.huy, at: env.ago(minutes: 28),
                   body: "مرحبا! نلتقي غدًا في المقهى الساعة العاشرة صباحًا، ولا تنس التقرير.")
        writer.add(from: Cast.huy, at: env.ago(minutes: 27), body: "明天上午十点在咖啡馆见面，好吗？请带上季度报告。")
        writer.add(from: Cast.me, at: env.ago(minutes: 20), body: "Mình đổi giờ họp sang 4 giờ rồi nhé.", isEdited: true)
        writer.add(from: Cast.me, at: env.ago(minutes: 19), body: "שלום, נתראה מחר")
        writer.add(from: Cast.me, at: env.ago(minutes: 5), body: "Tin này chưa gửi được.",
                   delivery: .failed(isRecoverable: true))
        writer.add(from: Cast.me, at: env.ago(minutes: 1), body: "Đang gửi tin này, chờ một chút.",
                   delivery: .sending())
        return ScriptedScript(name: name, title: "Huy", context: context,
                              initial: writer.items, names: Cast.names)
    }

    static func chatMediaFiles(_ env: ScriptedEnvironment) -> ScriptedScript {
        let name = ScriptedScenario.chatMediaFiles.rawValue
        let context = RoomContext(kind: .person, ownUserID: Cast.me)
        var writer = ScriptedWriter(scenario: name, context: context, calendar: env.calendar)
        let files = [
            ("bao-cao.pdf", "application/pdf"), ("ghi-chu.docx", "application/vnd.openxmlformats-officedocument.wordprocessingml.document"),
            ("du-lieu.xlsx", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"),
            ("trinh-bay.pptx", "application/vnd.openxmlformats-officedocument.presentationml.presentation"),
            ("tai-lieu.zip", "application/zip"), ("doan-phim.mp4", "video/mp4"),
            ("ghi-am.m4a", "audio/mp4"), ("hinh.svg", "image/svg+xml"), ("du-lieu.bin", "application/octet-stream")
        ]
        for (index, file) in files.enumerated() {
            writer.add(.file(name: file.0), from: Cast.lan,
                       at: env.ago(minutes: Double(files.count - index)),
                       media: scriptedMedia(name + ".file." + String(index),
                                            mimetype: file.1, filename: file.0))
        }
        return ScriptedScript(name: name, title: "Lan", context: context,
                              initial: writer.items, names: Cast.names)
    }

    static func chatVoiceNotes(_ env: ScriptedEnvironment) -> ScriptedScript {
        let name = ScriptedScenario.chatVoiceNotes.rawValue
        let context = RoomContext(kind: .person, ownUserID: Cast.me)
        var writer = ScriptedWriter(scenario: name, context: context, calendar: env.calendar)
        func voice(_ handle: String, milliseconds: Int, seed: Int) -> ChatMedia {
            var media = scriptedMedia(name + "." + handle, mimetype: "audio/ogg", filename: "Voice note.ogg")
            media.nativeKind = .audio
            media.isVoice = true
            media.voiceDurationMilliseconds = milliseconds
            media.voiceWaveform = (0..<100).map { UInt16(120 + abs(($0 * seed) % 800 - 400) * 2) }
            return media
        }
        writer.add(from: Cast.minhAnh, at: env.ago(minutes: 6), body: "Nghe thử nhé")
        writer.add(.file(name: "Voice note.ogg"), from: Cast.minhAnh, at: env.ago(minutes: 5),
                   media: voice("received", milliseconds: 4_200, seed: 37))
        writer.add(.file(name: "Voice note.ogg"), from: Cast.me, at: env.ago(minutes: 2),
                   media: voice("sent", milliseconds: 12_700, seed: 53))
        return ScriptedScript(name: name, title: "Minh Anh", context: context,
                              initial: writer.items, names: Cast.names)
    }

    static func chatMediaSend(_ env: ScriptedEnvironment) -> ScriptedScript {
        ScriptedScript(name: ScriptedScenario.chatMediaSend.rawValue, title: "Lan",
                       context: RoomContext(kind: .person, ownUserID: Cast.me),
                       initial: [], names: Cast.names)
    }

    static func chatMediaUpload(_ env: ScriptedEnvironment) -> ScriptedScript {
        let name = ScriptedScenario.chatMediaUpload.rawValue
        let context = RoomContext(kind: .person, ownUserID: Cast.me)
        var writer = ScriptedWriter(scenario: name, context: context, calendar: env.calendar)
        writer.add(.image(width: 1200, height: 900), from: Cast.me, at: env.ago(minutes: 4),
                   media: scriptedMedia(name + ".queued", mimetype: "image/jpeg", filename: "queued.jpg"),
                   delivery: .sending())
        writer.add(.image(width: 900, height: 1200), from: Cast.me, at: env.ago(minutes: 3),
                   media: scriptedMedia(name + ".progress", mimetype: "image/jpeg", filename: "progress.jpg"),
                   delivery: .sending(progress: 0.4))
        writer.add(.file(name: "bao-cao.pdf"), from: Cast.me, at: env.ago(minutes: 2),
                   media: scriptedMedia(name + ".file", mimetype: "application/pdf", filename: "bao-cao.pdf"),
                   delivery: .sending(progress: 0.7))
        writer.add(.image(width: 1000, height: 1000), from: Cast.me, at: env.ago(minutes: 1),
                   media: scriptedMedia(name + ".failed", mimetype: "image/jpeg", filename: "failed.jpg"),
                   delivery: .failed(isRecoverable: true))
        return ScriptedScript(name: name, title: "Lan", context: context,
                              initial: writer.items, names: Cast.names)
    }

    static func chatMediaRefusal(_ env: ScriptedEnvironment) -> ScriptedScript {
        ScriptedScript(name: ScriptedScenario.chatMediaRefusal.rawValue, title: "Lan",
                       context: RoomContext(kind: .person, ownUserID: Cast.me),
                       initial: [], names: Cast.names)
    }

    static func chatMediaAnswers(_ env: ScriptedEnvironment) -> ScriptedScript {
        let name = ScriptedScenario.chatMediaAnswers.rawValue
        let context = RoomContext(kind: .appBot, ownUserID: Cast.me, agentUserIDs: [Cast.moon])
        var writer = ScriptedWriter(scenario: name, context: context, calendar: env.calendar)
        writer.add(.image(width: 1600, height: 900), from: Cast.moon, at: env.ago(minutes: 2),
                   body: "Bản đồ bầu trời hôm nay.",
                   media: scriptedMedia(name + ".answer.image", mimetype: "image/jpeg", filename: "sky.jpg"))
        writer.add(.file(name: "ghi-chu.pdf"), from: Cast.moon, at: env.ago(minutes: 1),
                   body: "Ghi chú của Moon.",
                   media: scriptedMedia(name + ".answer.file", mimetype: "application/pdf", filename: "ghi-chu.pdf"))
        return ScriptedScript(name: name, title: "Moon", context: context,
                              initial: writer.items, names: Cast.names)
    }

    static func botMoonNotices(_ env: ScriptedEnvironment) -> ScriptedScript {
        let name = ScriptedScenario.botMoonNotices.rawValue
        let context = RoomContext(kind: .appBot, ownUserID: Cast.me, agentUserIDs: [Cast.moon])
        var writer = ScriptedWriter(scenario: name, context: context, calendar: env.calendar)
        let codes = ["needs_setup", "needs_setup",
                     "needs_intake", "unsupported_content", "message_too_long", "cannot_read",
                     "unverified_sender", "needs_setup", "link_pending", "allowance_exhausted", "busy",
                     "rate_limited", "app_unavailable", "app_timeout", "outcome_unknown", "missed_while_offline",
                     "sent_before_link", "andy_group_declined", "joined", "now_group", "andy_leaving"]
        for (index, code) in codes.enumerated() {
            let action: String = switch code {
            case "needs_setup", "needs_intake": #"{"app":"moon","kind":"open_setup"}"#
            case "link_pending": #"{"app":"moon","kind":"open_app_route","route_id":"readings"}"#
            case "joined": #"{"app":"moon","kind":"open_bot_dm"}"#
            default: "null"
            }
            let meta = noticeEvent(code: code, action: action)
            writer.add(.notice, from: Cast.moon, at: env.ago(minutes: Double(codes.count - index)),
                       body: "Thông báo từ Moon.\nMoon notice.", appBotMeta: meta)
        }
        return ScriptedScript(name: name, title: "Moon", context: context,
                              initial: writer.items, names: Cast.names)
    }

    static func botMoonNoticeEdited(_ env: ScriptedEnvironment) -> ScriptedScript {
        let name = ScriptedScenario.botMoonNoticeEdited.rawValue
        let context = RoomContext(kind: .appBot, ownUserID: Cast.me, agentUserIDs: [Cast.moon])
        var writer = ScriptedWriter(scenario: name, context: context, calendar: env.calendar)
        let notice = writer.add(.notice, from: Cast.moon, at: env.ago(minutes: 1),
                                body: "Moon chưa trả lời.\nMoon has not answered.",
                                appBotMeta: noticeEvent(
                                    code: "needs_setup",
                                    action: #"{"app":"moon","kind":"open_setup"}"#
                                ))
        return ScriptedScript(
            name: name, title: "Moon", context: context, initial: writer.items,
            steps: [
                ScriptedStep(at: 8, .editNotice(
                    id: notice.id,
                    body: "Moon cần thêm thông tin.\nMoon needs more details.",
                    appBotMeta: noticeEvent(
                        code: "needs_intake",
                        action: #"{"app":"moon","kind":"open_setup"}"#
                    )
                )),
            ],
            names: Cast.names
        )
    }

    static func botMoonNoticeSpoofed(_ env: ScriptedEnvironment) -> ScriptedScript {
        let name = ScriptedScenario.botMoonNoticeSpoofed.rawValue
        let context = RoomContext(kind: .appBot, ownUserID: Cast.me, agentUserIDs: [Cast.moon])
        var writer = ScriptedWriter(scenario: name, context: context, calendar: env.calendar)
        let values: [(itemSender: String, eventSender: String, metadata: String)] = [
            (Cast.moon, Cast.andy,
             #"{"action":null,"app_id":"\#(Cast.moonAppID)","code":"needs_setup","kind":"notice","turn_id":null,"v":1}"#),
            (Cast.moon, Cast.moon,
             #"{"action":null,"app_id":"\#(Cast.moonAppID)","code":"needs_setup","extra":true,"kind":"notice","turn_id":null,"v":1}"#),
            (Cast.moon, Cast.moon,
             #"{"action":{"app":"moon","kind":"unknown"},"app_id":"\#(Cast.moonAppID)","code":"needs_setup","kind":"notice","turn_id":null,"v":1}"#),
            (Cast.moon, Cast.moon,
             #"{"action":{"app":"moon","kind":"open_app_route","route_id":"purchase"},"app_id":"\#(Cast.moonAppID)","code":"needs_setup","kind":"notice","turn_id":null,"v":1}"#)
        ]
        for (index, value) in values.enumerated() {
            writer.add(.notice, from: value.itemSender,
                       at: env.ago(minutes: Double(values.count - index)),
                       body: "Thông báo không được xác thực.",
                       appBotMeta: eventEnvelope(metadata: value.metadata, sender: value.eventSender))
        }
        return ScriptedScript(name: name, title: "Moon", context: context,
                              initial: writer.items, names: Cast.names)
    }

    static func botContinueOnMac(_ env: ScriptedEnvironment) -> ScriptedScript {
        botMoonNotice(env, named: ScriptedScenario.botContinueOnMac.rawValue,
                      code: "needs_setup", action: #"{"app":"moon","kind":"open_setup"}"#)
    }

    static func botMoonChat(_ env: ScriptedEnvironment) -> ScriptedScript {
        botMoonNotice(env, named: ScriptedScenario.botMoonChat.rawValue,
                      code: "link_pending", action: "null")
    }

    static func botMoonEmpty(_ env: ScriptedEnvironment) -> ScriptedScript {
        emptyBot(named: ScriptedScenario.botMoonEmpty.rawValue)
    }

    static func botMoonRoomJoin(_ env: ScriptedEnvironment) -> ScriptedScript {
        let name = ScriptedScenario.botMoonRoomJoin.rawValue
        let context = RoomContext(kind: .appBot, ownUserID: Cast.me, agentUserIDs: [Cast.moon])
        var writer = ScriptedWriter(scenario: name, context: context, calendar: env.calendar)
        writer.add(from: Cast.moon, at: env.ago(minutes: 1), body: "Moon đã sẵn sàng trò chuyện.")
        return ScriptedScript(name: name, title: "Moon", context: context,
                              initial: writer.items, names: Cast.names)
    }
    static func botMoonRoomJoinFails(_ env: ScriptedEnvironment) -> ScriptedScript {
        emptyBot(named: ScriptedScenario.botMoonRoomJoinFails.rawValue)
    }
    static func botAccentFallback(_ env: ScriptedEnvironment) -> ScriptedScript {
        botMoonNotice(env, named: ScriptedScenario.botAccentFallback.rawValue,
                      code: "needs_setup", action: #"{"app":"moon","kind":"open_setup"}"#)
    }

    private static func emptyBot(named name: String) -> ScriptedScript {
        ScriptedScript(name: name, title: "Moon",
                       context: RoomContext(kind: .appBot, ownUserID: Cast.me, agentUserIDs: [Cast.moon]),
                       initial: [], names: Cast.names)
    }

    private static func botMoonNotice(_ env: ScriptedEnvironment, named name: String,
                                      code: String, action: String) -> ScriptedScript {
        let context = RoomContext(kind: .appBot, ownUserID: Cast.me, agentUserIDs: [Cast.moon])
        var writer = ScriptedWriter(scenario: name, context: context, calendar: env.calendar)
        let meta = noticeEvent(code: code, action: action)
        writer.add(.notice, from: Cast.moon, at: env.ago(minutes: 1),
                   body: "Thông báo từ Moon.\nMoon notice.", appBotMeta: meta)
        return ScriptedScript(name: name, title: "Moon", context: context,
                              initial: writer.items, names: Cast.names)
    }

    private static func scriptedMedia(_ handle: String, mimetype: String,
                                      filename: String) -> ChatMedia {
        ChatMedia(sourceHandle: "scripted:" + handle,
                  thumbnailSourceHandle: "scripted:thumbnail:" + handle,
                  mimetype: mimetype, filename: filename,
                  isAnimated: mimetype == "image/gif", byteSize: 1_024)
    }

    private static func noticeEvent(code: String, action: String) -> String {
        let metadata = #"{"action":\#(action),"app_id":"\#(Cast.moonAppID)","code":"\#(code)","kind":"notice","turn_id":null,"v":1}"#
        return eventEnvelope(metadata: metadata, sender: Cast.moon)
    }

    private static func eventEnvelope(metadata: String, sender: String) -> String {
        #"{"content":{"io.atum.app_bot":\#(metadata)},"sender":"\#(sender)"}"#
    }
}
#endif
