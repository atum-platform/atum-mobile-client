#if DEBUG
import Foundation

extension ScriptedChats {
    /// The long answer in `chat.bubbles` (row `row.chat.bubbles.long`).
    static let bubblesLongID = "chat.bubbles.long"
    /// Quân's long message in `chat.bubbles-group`.
    static let bubblesGroupLongID = "chat.bubbles-group.long"
    /// v1.0.1 group typing in `chat.bubbles-group`: four members type from
    /// 1 s, so the footer shows three faces, "Quân, Huy +2" and the "many"
    /// sentence. Off by default, so the App Store capture stays as it was.
    static let groupTypingFlag = "-AtumUITestGroupTyping"

    /// Bubble width, tight hug and the long-message fold (owner, 2026-11-11),
    /// in my assistant's chat: short lines both ways, my wrapped question, a
    /// long answer that is final when the chat opens (it starts folded),
    /// then my thanks and a wrapped four-line answer at the bottom.
    static func chatBubbles(_ env: ScriptedEnvironment) -> ScriptedScript {
        let name = ScriptedScenario.chatBubbles.rawValue
        var writer = ScriptedWriter(scenario: name, context: assistant, calendar: env.calendar)
        writer.add(from: Cast.me, at: env.ago(minutes: 30), body: "Chào Atum")
        writer.add(from: Cast.atum, at: env.ago(minutes: 29), body: "Chào bạn! Mình giúp gì được?")
        let question = writer.add(from: Cast.me, at: env.ago(minutes: 20),
                                  body: "Lên giúp mình kế hoạch cả tuần tới nhé: việc chính mỗi ngày, giờ họp và những gì cần chuẩn bị trước.")
        let long = writer.add(from: Cast.atum, at: env.ago(minutes: 19), body: longAnswer(seed: 41),
                              replyTo: question.eventID)
        writer.add(from: Cast.me, at: env.ago(minutes: 10), body: "Cảm ơn nhé!", receipts: [Cast.atum])
        writer.add(from: Cast.atum, at: env.ago(minutes: 9),
                   body: "Không có gì! Mình đã lưu kế hoạch vào ghi chú của bạn. Nếu lịch họp thay đổi, cứ nhắn mình, mình sẽ sắp xếp lại các việc còn lại trong tuần cho phù hợp.")
        var items = writer.items
        rename(&items, long.id, to: bubblesLongID)
        return ScriptedScript(name: name, title: "Atum", context: assistant, initial: items,
                              replies: atumReplies, names: Cast.names)
    }

    /// The same in a group, with faces: the far-side gap holds and the face
    /// gutter narrows bubbles on the near side. Quân's long message is under
    /// a screen and a half, so it stays open since the fold moved to about
    /// 2.25 screens (2026-12-11; `MessageFold`).
    static func chatBubblesGroup(_ env: ScriptedEnvironment) -> ScriptedScript {
        let name = ScriptedScenario.chatBubblesGroup.rawValue
        let context = RoomContext(kind: .group, ownUserID: Cast.me)
        var writer = ScriptedWriter(scenario: name, context: context, calendar: env.calendar)
        var random = ScriptedRandom(seed: 43)
        writer.add(from: Cast.quan, at: env.ago(minutes: 40), body: "Chào cả nhóm!")
        writer.add(from: Cast.huy, at: env.ago(minutes: 39), body: "Chào Quân")
        let long = writer.add(from: Cast.quan, at: env.ago(minutes: 35),
                              body: (0..<6).map { _ in ScriptedText.paragraph(&random, sentences: 4) }
                                  .joined(separator: "\n\n"))
        writer.add(from: Cast.huy, at: env.ago(minutes: 30),
                   body: "Mình đọc rồi, phần ngân sách cần xem lại một chút trước buổi họp thứ Năm.")
        writer.add(from: Cast.huy, at: env.ago(minutes: 29), body: "Ok?")
        writer.add(from: Cast.me, at: env.ago(minutes: 20),
                   body: "Mình sẽ gửi bảng ngân sách mới trước trưa mai để mọi người kịp xem.",
                   receipts: [Cast.quan, Cast.huy])
        writer.add(from: Cast.me, at: env.ago(minutes: 19), body: "👍")
        var items = writer.items
        rename(&items, long.id, to: bubblesGroupLongID)
        let steps = ProcessInfo.processInfo.arguments.contains(groupTypingFlag)
            ? [ScriptedStep(at: 1, .typing([Cast.quan, Cast.huy, Cast.minh, Cast.hoa]))] : []
        return ScriptedScript(name: name, title: "Nhóm thử", context: context, initial: items, steps: steps,
                              replies: ScriptedReplies(sender: Cast.quan, seenAfter: 1.5), names: Cast.names)
    }

    /// The live answer in `chat.bubbles-live`: Atum's answer to my first send.
    static let bubblesLiveID = "chat.bubbles-live.answer-1"

    /// The fold's reader rules (owner, 2026-11-12), in my assistant's chat.
    /// Nothing happens until I send (the trigger, so a UI test sees every
    /// phase however long the launch takes): Atum types 0.8 s after the send,
    /// its answer arrives at 1.5 s and grows in place every 8 s, to several
    /// screens, while it types; typing stops 8 s after the last growth, the
    /// (8 s, not 4: the hosted runner needs the room to see it growing.)
    /// answer is final and folds, its "Show more" at the bottom of the chat.
    static func chatBubblesLive(_ env: ScriptedEnvironment) -> ScriptedScript {
        let name = ScriptedScenario.chatBubblesLive.rawValue
        let initial = shortTranscript(name: name, messages: 12, env: env, seed: 51, minutesAgo: 5)
        let full = longAnswer(seed: 52)
        let paragraphs = full.components(separatedBy: "\n\n")
        func part(_ count: Int) -> String { paragraphs.prefix(count).joined(separator: "\n\n") }
        // UI automation can take longer than the normal stream to dismiss
        // the keyboard and take its first snapshot on a hosted simulator.
        // Keep the ordinary fixture clock (and player tests) unchanged.
        let interval: TimeInterval = ProcessInfo.processInfo.arguments.contains("-AtumUITestSlowBubbleStream") ? 20 : 8
        let replies = ScriptedReplies(sender: Cast.atum, seenAfter: 0.5, typingAfter: 0.8, answerAfter: 1.5,
                                      bodies: [full], stream: ScriptedStream(bodies: [part(3), part(7), full], every: interval))
        return ScriptedScript(name: name, title: "Atum", context: assistant, initial: initial, replies: replies,
                              names: Cast.names)
    }

    /// A fixed row ID for a test to find.
    private static func rename(_ items: inout [ChatItem], _ id: String, to fixed: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].id = fixed
        items[index].eventOrTransactionId = .event("$" + fixed)
    }
}
#endif
