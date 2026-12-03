#if DEBUG
import Foundation

/// Settled, fictional conversations for the release screenshots. The
/// ordinary regression fixtures still exercise loading, errors and notices.
enum ScriptedAppStore {
    typealias Cast = ScriptedCast

    enum Language: String {
        case en, vi, ja
        case simplified = "zh-Hans"
        case traditional = "zh-Hant"
    }

    static func selection(named name: String, language: Language, environment env: ScriptedEnvironment)
        -> ScriptedSelection? {
        let copy = Copy(language)
        if name == ScriptedScenario.homeRoster.rawValue {
            return ScriptedSelection(name: name, chat: nil, roster: roster(copy, env: env))
        }

        let title: String
        let topic: String?
        let context: RoomContext
        let messages: [(sender: String, body: String)]
        switch name {
        case ScriptedScenario.chatBubbles.rawValue:
            title = "Atum"
            topic = nil
            context = ScriptedChats.assistant
            messages = [(Cast.me, copy.assistantQuestion), (Cast.atum, copy.assistantAnswer)]
        case ScriptedScenario.chatBubblesGroup.rawValue:
            title = copy.groupTitle
            topic = copy.trailPlanTitle
            context = RoomContext(kind: .group, ownUserID: Cast.me, agentUserIDs: [Cast.atum])
            messages = [(Cast.me, copy.groupQuestion), (Cast.huy, copy.groupTime),
                        (Cast.hoa, copy.groupSupplies), (Cast.atum, copy.groupAnswer)]
        case ScriptedScenario.botMoonChat.rawValue:
            title = "Moon"
            topic = nil
            context = RoomContext(kind: .appBot, ownUserID: Cast.me, agentUserIDs: [Cast.moon])
            messages = [(Cast.me, copy.moonQuestion), (Cast.moon, copy.moonAnswer)]
        default:
            return nil
        }

        var writer = ScriptedWriter(scenario: name, context: context, calendar: env.calendar)
        for (index, message) in messages.enumerated() {
            writer.add(from: message.sender, at: env.ago(minutes: Double(messages.count - index) * 2),
                       body: message.body)
        }
        let script = ScriptedScript(name: name, title: title, context: context,
                                    initial: writer.items, names: Cast.names, topic: topic)
        return ScriptedSelection(name: name, chat: script, roster: nil)
    }

    private static func roster(_ copy: Copy, env: ScriptedEnvironment) -> ScriptedRoster {
        var roster = ScriptedRosters.homeRoster(env)
        roster.rooms = roster.rooms.compactMap { room in
            var room = room
            switch room.roomID {
            case "!atum-plain:atum.test":
                room.latestBody = copy.assistantQuestion
                room.opens = ScriptedScenario.chatBubbles.rawValue
            case "!lan:atum.test":
                room.latestBody = copy.friendPreview
            case "!hoa:atum.test":
                room.latestBody = copy.secondFriendPreview
            case "!gia-dinh:atum.test":
                room.name = copy.groupTitle
                room.members = [Cast.huy, Cast.hoa, Cast.atum]
                room.encrypted = false
                room.latestSenderID = Cast.atum
                room.latestPreviewContent = nil
                room.latestBody = copy.groupAnswer
                room.opens = ScriptedScenario.chatBubblesGroup.rawValue
            case "!moon-plain:atum.test":
                room.latestPreviewContent = nil
                room.latestBody = copy.moonAnswer
                room.opens = ScriptedScenario.botMoonChat.rawValue
            default:
                return nil
            }
            return room
        }
        roster.apps = roster.apps.filter { $0.botUserID == Cast.moon }
        return roster
    }

    private struct Copy {
        let assistantQuestion: String
        let assistantAnswer: String
        let trailPlanTitle: String
        let groupTitle: String
        let groupQuestion: String
        let groupTime: String
        let groupSupplies: String
        let groupAnswer: String
        let friendPreview: String
        let secondFriendPreview: String
        let moonQuestion: String
        let moonAnswer: String

        init(_ language: Language) {
            switch language {
            case .en:
                assistantQuestion = "Help me plan a relaxed Saturday hike with friends."
                trailPlanTitle = "Saturday trail plan"
                assistantAnswer = """
                    ## \(trailPlanTitle)

                    **Start at 9:00** at the trailhead. Take the shaded loop and leave time for photos.

                    1. **10:15 · Lookout** — stop for water and a snack.
                    2. **11:30 · Picnic** — take lunch by the creek.
                    3. **13:00 · Trailhead** — follow the shorter return route.

                    **Pack:** Water, a light jacket and a map saved offline.
                    """
                groupTitle = "Weekend hike"
                groupQuestion = "Atum, can you pull our Saturday plans together?"
                groupTime = "I can meet at the trailhead at 9."
                groupSupplies = "I'll bring snacks and the trail map."
                groupAnswer = "The plan is set: meet at 9, take the shaded loop and stop by the creek for lunch."
                friendPreview = "I'll send you the trail map tonight."
                secondFriendPreview = "I found a good picnic spot."
                moonQuestion = "Give me a quiet reflection for the week ahead."
                moonAnswer = """
                    **Make room for one thing.**

                    Pick a small project to finish this week. Give it a little time each morning before the day fills up.

                    On Friday, ask yourself: what felt easier when I gave it my full attention?
                    """
            case .vi:
                assistantQuestion = "Lên giúp mình lịch đi bộ thư thả với bạn bè vào thứ Bảy nhé."
                trailPlanTitle = "Lịch đi bộ thứ Bảy"
                assistantAnswer = """
                    ## \(trailPlanTitle)

                    **9:00 xuất phát** ở đầu đường mòn. Chọn vòng đường có bóng cây và dành thời gian chụp ảnh.

                    1. **10:15 · Điểm ngắm cảnh** — nghỉ uống nước và ăn nhẹ.
                    2. **11:30 · Dã ngoại** — ăn trưa bên suối.
                    3. **13:00 · Đầu đường mòn** — quay về theo lối ngắn hơn.

                    **Mang theo:** Nước, áo khoác nhẹ và bản đồ đã tải về.
                    """
                groupTitle = "Đi bộ cuối tuần"
                groupQuestion = "Atum, tổng hợp kế hoạch thứ Bảy giúp cả nhóm nhé?"
                groupTime = "9 giờ mình có thể có mặt ở đầu đường mòn."
                groupSupplies = "Mình sẽ mang đồ ăn nhẹ và bản đồ."
                groupAnswer = "Chốt nhé: gặp lúc 9 giờ, đi vòng đường có bóng cây rồi dừng ăn trưa bên suối."
                friendPreview = "Tối nay mình gửi bản đồ đường mòn nhé."
                secondFriendPreview = "Mình tìm được chỗ dã ngoại hay lắm."
                moonQuestion = "Gợi ý cho mình một điều để suy ngẫm trong tuần tới nhé."
                moonAnswer = """
                    **Dành chỗ cho một việc.**

                    Chọn một việc nhỏ để hoàn thành trong tuần này. Mỗi sáng, dành cho việc ấy chút thời gian trước khi ngày trở nên bận rộn.

                    Đến thứ Sáu, hãy tự hỏi: điều gì trở nên dễ hơn khi mình thật sự tập trung?
                    """
            case .ja:
                assistantQuestion = "友達と土曜日にのんびり歩けるハイキングの計画を立てて。"
                trailPlanTitle = "土曜日のハイキング"
                assistantAnswer = """
                    ## \(trailPlanTitle)

                    **9:00に登山口を出発。** 木陰の周回コースを選び、写真を撮る時間も取りましょう。

                    1. **10:15 · 展望台**で水分補給とおやつ。
                    2. **11:30 · 小川のそば**でお昼ごはん。
                    3. **13:00 · 登山口**へ近道で戻る。

                    **持ち物：** 水、薄手の上着、保存した地図。
                    """
                groupTitle = "週末のハイキング"
                groupQuestion = "Atum、土曜日の予定をまとめてもらえる？"
                groupTime = "9時なら登山口に集合できるよ。"
                groupSupplies = "おやつと地図を持っていくね。"
                groupAnswer = "9時に集合して木陰のコースへ。お昼は小川のそばで休憩しましょう。"
                friendPreview = "今夜、コースの地図を送るね。"
                secondFriendPreview = "ピクニックに良さそうな場所を見つけたよ。"
                moonQuestion = "来週を穏やかに迎えるために、考えるヒントをください。"
                moonAnswer = """
                    **ひとつのことに時間を取る。**

                    今週中に終えたい小さなことをひとつ選びましょう。忙しくなる前の朝に、少しずつ取り組んでみてください。

                    金曜日に振り返ってみましょう。集中したことで、何が楽になりましたか？
                    """
            case .simplified:
                assistantQuestion = "帮我安排周六和朋友一起轻松徒步的行程。"
                trailPlanTitle = "周六徒步计划"
                assistantAnswer = """
                    ## \(trailPlanTitle)

                    **9:00 从步道入口出发。** 走有树荫的环线，留点时间拍照。

                    1. **10:15 · 观景台**，停下来喝水、吃点零食。
                    2. **11:30 · 溪边**，坐下来吃午餐。
                    3. **13:00 · 步道入口**，从较短的路线返回。

                    **随身携带：** 水、薄外套和离线地图。
                    """
                groupTitle = "周末徒步"
                groupQuestion = "Atum，能帮我们整理一下周六的安排吗？"
                groupTime = "我九点能到步道入口。"
                groupSupplies = "我来带零食和步道地图。"
                groupAnswer = "安排好啦：九点集合，走有树荫的环线，中午在溪边吃饭。"
                friendPreview = "今晚我把步道地图发给你。"
                secondFriendPreview = "我找到一个适合野餐的地方。"
                moonQuestion = "给我一个适合在新的一周安静思考的问题。"
                moonAnswer = """
                    **给一件事留出时间。**

                    选一件这周想完成的小事。每天早上趁还没忙起来，花一点时间做它。

                    到周五，问问自己：当我专心做这件事时，什么变得更容易了？
                    """
            case .traditional:
                assistantQuestion = "幫我規劃週六和朋友一起輕鬆健行的行程。"
                trailPlanTitle = "週六健行計畫"
                assistantAnswer = """
                    ## \(trailPlanTitle)

                    **9:00 從步道入口出發。** 走有樹蔭的環線，留點時間拍照。

                    1. **10:15 · 觀景台**，停下來喝水、吃點零食。
                    2. **11:30 · 溪邊**，坐下來吃午餐。
                    3. **13:00 · 步道入口**，從較短的路線返回。

                    **隨身攜帶：** 水、薄外套和離線地圖。
                    """
                groupTitle = "週末健行"
                groupQuestion = "Atum，能幫我們整理一下週六的安排嗎？"
                groupTime = "我九點能到步道入口。"
                groupSupplies = "我來帶零食和步道地圖。"
                groupAnswer = "安排好啦：九點集合，走有樹蔭的環線，中午在溪邊吃飯。"
                friendPreview = "今晚我把步道地圖傳給你。"
                secondFriendPreview = "我找到一個適合野餐的地方。"
                moonQuestion = "給我一個適合在新的一週安靜思考的問題。"
                moonAnswer = """
                    **給一件事留出時間。**

                    選一件這週想完成的小事。每天早上趁還沒忙起來，花一點時間做它。

                    到週五，問問自己：當我專心做這件事時，什麼變得更容易了？
                    """
            }
        }
    }
}
#endif
