import ActivityKit
import Foundation

struct VoiceCaptureAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable, Sendable {
        enum Phase: String, Codable, Sendable {
            case recording, saving, savedOnPhone, sent, tooShort, micBusy, failed
        }

        var phase: Phase
        var startedAt: Date
        var endsAt: Date
    }

    var captureID: String
}
