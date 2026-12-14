import Foundation

/// Identifies protocol and learning traffic that belongs outside the chat surfaces.
public enum WorkProtocolFilter {
    private static let firstRunGreetingPrefix = "io.atum.first-run.greeting/1 "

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

    /// Matches Desktop's historical hidden first-run greeting seed:
    /// `^io\.atum\.first-run\.greeting\/1 (en|vi)(?: [^\r\n]{1,80})?$`
    public static func isFirstRunGreetingSeed(_ body: String) -> Bool {
        let scalars = body.unicodeScalars
        let prefix = firstRunGreetingPrefix.unicodeScalars
        guard scalars.starts(with: prefix) else { return false }
        let rest = scalars.dropFirst(prefix.count)
        let afterLocale: String.UnicodeScalarView.SubSequence
        if rest.starts(with: "en".unicodeScalars) || rest.starts(with: "vi".unicodeScalars) {
            afterLocale = rest.dropFirst(2)
        } else {
            return false
        }
        if afterLocale.isEmpty { return true }
        guard afterLocale.first == " " else { return false }
        let name = afterLocale.dropFirst()
        guard !name.isEmpty else { return false }
        var scalarCount = 0
        for scalar in name {
            if scalar == "\r" || scalar == "\n" { return false }
            scalarCount += 1
            if scalarCount > 80 { return false }
        }
        return true
    }

    public static func isHiddenFirstRunGreetingSeed(body: String, isOwn: Bool) -> Bool {
        isOwn && isFirstRunGreetingSeed(body)
    }

    public static func isHiddenFirstRunGreetingSeed(json: String?, isOwn: Bool) -> Bool {
        guard isOwn,
              let json,
              let event = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
              event["type"] as? String == "m.room.message",
              let content = event["content"] as? [String: Any],
              content["msgtype"] as? String == "m.text",
              let body = content["body"] as? String else { return false }
        return isFirstRunGreetingSeed(body)
    }

    /// Fail-closed suppression for `atum.voice-transcript/1` sidecar notices:
    /// any event whose `content` object carries own key `"io.atum.voice_transcript"`
    /// (including malformed or future `v > 1` payloads) is hidden from chat bubbles,
    /// room-list previews, and unread counters.
    public static func isHiddenVoiceTranscriptEvent(json: String?) -> Bool {
        VoiceTranscriptContract.shouldSuppress(json: json)
    }
}
