import AtumChat
import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
let historySizes = [200, 2_200, 10_000]

if arguments == ["--projection-parity"] {
    printProjectionParity()
    exit(0)
}

/// Fixtures are prepared outside the timer. The checksum keeps results observable.
func measure(_ label: String, _ operation: () -> Int) {
    let warmup = operation()
    var samples: [Double] = []
    for _ in 0..<9 {
        let start = DispatchTime.now().uptimeNanoseconds
        let checksum = operation()
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        precondition(checksum == warmup)
        samples.append(Double(elapsed) / 1_000_000)
    }
    print(label, "median_ms", samples.sorted()[4], "checksum", warmup)
}

func messages(count: Int) -> [ChatItem] {
    (0..<count).map { index in
        ChatItem(id: String(index), kind: .message, sender: (index / 2).isMultiple(of: 2) ? "a" : "b",
                 timestamp: Date(timeIntervalSince1970: Double(index)), body: "Hello there")
    }
}

let room = RoomContext(kind: .group, ownUserID: "me")
let calendar = Calendar(identifier: .gregorian)

if arguments == ["--roster-previews"] {
    for count in [40, 1_000, 4_000] {
        let rooms = (0..<count).map { index in
            let id = "room-\(index)"
            return ChatListSnapshot.Room(id: id, roomID: id, kind: .person, name: id,
                                         preview: .init(prefix: .none, value: .text(id), sendState: .sent))
        }
        // A roster can grow beyond the last snapshot the on-disk store accepted.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ChatListSnapshotStore(directory: directory)
        try store.save(accountID: "fixture", rooms: Array(rooms.prefix(500)))
        guard let cached = store.load(accountID: "fixture")?.rooms else {
            fatalError("Missing benchmark snapshot")
        }
        for noticeSpacing in [0, 100, 1] {
            var live = rooms
            if noticeSpacing > 0 {
                for i in stride(from: 0, to: count, by: noticeSpacing) {
                    live[i].latestWasDeliveryNotice = true
                    live[i].preview.value = .empty
                }
            }
            let result = ChatListSnapshot.authoritative(cached: cached, live: live)
            precondition(result.count == live.count)
            for i in result.indices {
                let expected = i < cached.count && live[i].latestWasDeliveryNotice ? cached[i].preview : live[i].preview
                precondition(result[i].preview == expected)
            }
            measure("authoritative-\(count)-notice-spacing-\(noticeSpacing)") {
                let merged = ChatListSnapshot.authoritative(cached: cached, live: live)
                precondition(merged.first?.preview == cached.first?.preview)
                return merged.count
            }
        }
    }
    exit(0)
}

if arguments == ["--send-update"] {
    for count in [40, 2_200, 10_000] {
        let history = messages(count: count)
        let now = Date(timeIntervalSince1970: Double(count))
        let echo = ChatItem(id: "local.pending", kind: .message, sender: "me",
                            isOwn: true, isLocalEcho: true, timestamp: now,
                            delivery: .sending(), body: "Sending")
        var sent = echo
        sent.delivery = .sent(eventID: "accepted")
        let append: [ChatDiff] = [.pushBack(echo)]
        let settle: [ChatDiff] = [.set(index: count, item: sent)]
        let buffer = TimelineBuffer(items: history)
        var projector = TimelineProjector(generation: 1, context: room, calendar: calendar)
        _ = try projector.apply([.reset(history)], now: now)

        measure("send-buffer-\(count)") {
            var next = buffer
            let appended = try! next.apply(append)
            let settled = try! next.apply(settle)
            precondition(appended == .appendedAtEnd(count: 0, localEcho: true) && settled == .inPlace)
            precondition(next.items.last == sent)
            return next.items.count
        }
        measure("send-projection-\(count)") {
            var next = projector
            let pending = try! next.apply(append, now: now)
            let accepted = try! next.apply(settle, now: now)
            precondition(pending.snapshot.rows.last?.item == echo && accepted.snapshot.rows.last?.item == sent)
            return pending.snapshot.rows.count + accepted.snapshot.rows.count
        }

        // Receipt selection runs on the main actor after the projector hands
        // off the rows. The newest pending echo must leave the receipt on the
        // preceding server-accepted message.
        let accepted = try projector.apply([.pushBack(sent)], now: now)
        var core = ConversationCore(context: room)
        _ = core.attached(now: now)
        _ = core.receive(accepted, now: now)
        var pending = echo
        pending.id = "local.next"
        let incoming = try projector.apply([.pushBack(pending)], now: now)
        measure("receive-echo-\(count)") {
            var next = core
            let effects = next.receive(incoming, now: now)
            precondition(next.read.latestEventID == "accepted")
            return effects.count + next.snapshot.rows.count
        }
        measure("read-visibility-\(count)") {
            var next = core
            let effects = next.setBottomVisible(true, now: now)
            precondition(next.read.latestEventID == "accepted")
            return effects.count
        }
    }
    exit(0)
}

if arguments.first == "--projection-memory" {
    guard arguments.count == 2, let count = Int(arguments[1]), historySizes.contains(count) else {
        print("Usage: ChatBench --projection-memory 200|2200|10000")
        exit(2)
    }
    // Hold the prior publication while producing its replacement, as an open store does.
    let items = messages(count: count)
    var previous = [ChatRow]()
    var checksum = 0
    for _ in 0..<8 {
        let next = Projection.rows(items, context: room, options: .s1, calendar: calendar)
        checksum += next.count
        if previous.last?.isLatest == true { checksum += 1 }
        previous = next
    }
    precondition(checksum == count * 8 + 7)
    print("rows", count, "checksum", checksum)
    exit(0)
}

for count in historySizes {
    let items = messages(count: count)
    let rows = items.map { ChatRow(item: $0) }
    measure("group-\(count)") {
        Grouping.layout(rows, context: room, calendar: calendar).filter { $0.showsFace }.count
    }
    measure("project-\(count)") {
        Projection.rows(items, context: room, options: .s1, calendar: calendar).count
    }
}

measure("home-previews-500") {
    (0..<500).reduce(0) { $0 + RowPreview.flattenMarkdown("Hello there, message number \($1)").utf8.count }
}

for frequency in [1, 10] {
    let bodies = (0..<200).map { index in
        index.isMultiple(of: frequency) ? "See the notes at https://example.org/docs/\(index)" : "A message with no links today"
    }
    measure("shared-links-200-one-in-\(frequency)") {
        bodies.reduce(0) { $0 + SharedCollectionsPolicy.links(in: $1).count }
    }
}
