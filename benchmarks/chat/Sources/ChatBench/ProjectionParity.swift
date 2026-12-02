import AtumChat
import Foundation

/// Prints one row-array digest per fixture for comparison between two builds of the same toolchain.
func printProjectionParity() {
    precondition(ProcessInfo.processInfo.environment["SWIFT_DETERMINISTIC_HASHING"] == "1",
                 "Set SWIFT_DETERMINISTIC_HASHING=1 on both runs.")
    var state: UInt64 = 0xC0FFEE
    func next(_ upper: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int((state >> 28) % UInt64(upper))
    }
    let calendars: [Calendar.Identifier] = [.gregorian, .buddhist, .hebrew, .islamicCivil]
    let zones = ["America/Los_Angeles", "Pacific/Apia", "Europe/Paris", "Asia/Ho_Chi_Minh", "America/Havana"]
    let dates: [TimeInterval] = [1_772_956_800, 1_793_520_000, 1_325_239_200]
    let offsets: [TimeInterval] = [-18_000, -301, -1, 0, 1, 60, 300, 301, 86_400]
    let kinds: [RoomKind] = [.group, .assistant, .appBot, .person]
    for seed in 0..<1800 {
        var calendar = Calendar(identifier: calendars[seed % calendars.count])
        calendar.timeZone = TimeZone(identifier: zones[seed % zones.count])!
        var timestamp = Date(timeIntervalSince1970: dates[seed % dates.count])
        var context = RoomContext(kind: kinds[seed % kinds.count], ownUserID: "me", agentUserIDs: seed % 3 == 0 ? [] : ["agent"])
        context.showsGroupThreads = seed.isMultiple(of: 7)
        var items = [ChatItem]()
        for i in 0..<next(160) {
            timestamp.addTimeInterval(offsets[next(offsets.count)])
            let tag = next(15)
            let kind: ChatItem.Kind = switch tag {
            case 5: .dayDivider(timestamp)
            case 6: .readMarker
            case 7: .notice
            case 8: .roomState
            case 9: .timelineStart
            case 10: .placeholder(.redacted)
            case 11: .placeholder(.undecryptable)
            case 12: .file(name: "report")
            case 13: .image(width: 30, height: 60)
            default: .message
            }
            let sender = ["a", "b", "me", "agent"][next(4)]
            let id = String(i > 0 && next(20) == 0 ? i - 1 : i)
            let body = tag == 7 ? "Waiting for your Mac." : "Body " + id
            items.append(ChatItem(id: id, kind: kind, sender: sender, senderName: sender, isOwn: sender == "me",
                isLocalEcho: sender == "me" && next(4) == 0, timestamp: timestamp, eventOrTransactionId: .event("$" + id),
                body: body, isEdited: next(5) == 0, replyTo: next(6) == 0 ? "$" + String(max(0, i - 1)) : nil,
                threadRoot: next(12) == 0 ? "$0" : nil, receiptUserIDs: next(4) == 0 ? ["me", "a", "a", "b"] : [],
                redactedAsEndedTurn: next(4) == 0))
        }
        let rows = Projection.rows(items, context: context, typingNames: seed.isMultiple(of: 3) ? ["typing"] : [],
            isLoadingEarlier: seed.isMultiple(of: 11), options: seed.isMultiple(of: 5) ? .s1a : .s1,
            now: timestamp.addingTimeInterval(250), calendar: calendar)
        print(seed, items.count, rows.count, rows.hashValue)
    }
}
