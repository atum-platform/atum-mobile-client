import Foundation

/// Identifies learning traffic that belongs outside the chat surfaces.
public enum WorkProtocolFilter {
    public static func isHiddenLearningEvent(json: String?) -> Bool {
        guard let json,
              let event = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
              let content = event["content"] as? [String: Any] else { return false }

        if event["type"] as? String == "io.atum.work_learning"
            || content["msgtype"] as? String == "io.atum.work_learning" {
            return true
        }
        let request = content["io.atum.work_request"] as? [String: Any]
        if request?["intent"] as? String == "learning" { return true }

        guard let answer = content["io.atum.work_answer"] as? [String: Any] else { return false }
        if let learning = answer["learning"], !(learning is NSNull) { return true }
        return content["body"] as? String == "\u{2063}"
    }
}
