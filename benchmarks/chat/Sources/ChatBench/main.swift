import AtumChat
import Foundation

if CommandLine.arguments.dropFirst().elementsEqual(["--projection-parity"]) {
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

for count in [200, 2_200, 10_000] {
    let room = RoomContext(kind: .group, ownUserID: "me")
    let calendar = Calendar(identifier: .gregorian)
    let items = (0..<count).map { index in
        ChatItem(id: String(index), kind: .message, sender: (index / 2).isMultiple(of: 2) ? "a" : "b",
                 timestamp: Date(timeIntervalSince1970: Double(index)), body: "Hello there")
    }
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
