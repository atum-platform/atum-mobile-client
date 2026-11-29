import Foundation

public enum AgentScreenAsk {
    /// The input is the raw timeline, oldest first. A delivery echo can end
    /// the exchange once Matrix has accepted it, but it cannot supply an ask.
    public static func eventID(in items: [ChatItem], agentUserID: String) -> String? {
        for item in items.reversed() {
            guard item.threadRoot == nil else { continue }
            switch item.kind {
            case .message, .notice, .image, .file: break
            default: continue
            }
            if case .sending = item.delivery { continue }
            if case .failed = item.delivery { continue }
            if item.isOwn { return nil }
            guard item.sender == agentUserID, item.delivery == .remote,
                  !item.isLocalEcho, case let .event(id)? = item.eventOrTransactionId,
                  isEventID(id) else { continue }
            if let progress = item.progress {
                if progress.phase == .waiting { return id }
            } else if item.kind != .notice {
                return id
            }
        }
        return nil
    }

    public static func isEventID(_ value: String) -> Bool {
        value.first == "$" && (2...512).contains(value.utf16.count)
            && !value.contains(where: \.isWhitespace)
    }
}

public enum AgentScreenPendingCopy {
    /// Desktop wave 4m's key (pinned since desktop `a0e27fd7`). The table
    /// below is the same five values, kept only as a defensive fallback.
    public static let exportKey = AgentScreenCopyKey.continueMessage.exportKey

    public static func continueMessage(locale: String, exported: String? = nil) -> String {
        if let exported, !exported.isEmpty { return exported }
        let language = Locale(identifier: locale).identifier.replacingOccurrences(of: "_", with: "-").lowercased()
        switch language.split(separator: "-").first {
        case "vi": return "Xong rồi, bạn làm tiếp nhé."
        case "ja": return "終わりました。続けてください。"
        case "zh":
            let parts = language.split(separator: "-")
            return parts.contains(where: { ["hant", "tw", "hk", "mo"].contains($0) })
                ? "好了，請繼續。" : "好了，请继续。"
        default: return "Done, carry on."
        }
    }
}
