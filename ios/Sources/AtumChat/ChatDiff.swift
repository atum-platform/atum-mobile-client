public enum ChatDiff: Equatable, Sendable {
    case append([ChatItem])
    case clear
    case pushFront(ChatItem)
    case pushBack(ChatItem)
    case popFront
    case popBack
    case insert(index: Int, item: ChatItem)
    case set(index: Int, item: ChatItem)
    case remove(index: Int)
    case truncate(length: Int)
    case reset([ChatItem])
}

extension ChatDiff {
    public var carriedItems: [ChatItem] {
        switch self {
        case let .append(values), let .reset(values): values
        case let .pushFront(value), let .pushBack(value), let .insert(_, value), let .set(_, value): [value]
        case .clear, .popFront, .popBack, .remove, .truncate: []
        }
    }

    public static func probeShape(_ diffs: [ChatDiff]) -> String {
        diffs.map(\.probeLabel).joined(separator: ",")
    }

    var probeLabel: String {
        func tag(_ item: ChatItem) -> String {
            item.kind.isVirtual ? "virtual" : (item.isLocalEcho ? "echo" : "remote")
        }
        switch self {
        case let .append(values): return "append×\(values.count)"
        case .clear: return "clear"
        case let .pushFront(value): return "pushFront:" + tag(value)
        case let .pushBack(value): return "pushBack:" + tag(value)
        case .popFront: return "popFront"
        case .popBack: return "popBack"
        case let .insert(index, value): return "insert@\(index):" + tag(value)
        case let .set(index, value): return "set@\(index):" + tag(value)
        case let .remove(index): return "remove@\(index)"
        case let .truncate(length): return "truncate@\(length)"
        case let .reset(values): return "reset×\(values.count)"
        }
    }
}
