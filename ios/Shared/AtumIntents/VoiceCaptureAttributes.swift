import ActivityKit
import Foundation

struct VoiceCaptureAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable, Sendable {
        /// `sending`: saved on this iPhone while delivery is still running past
        /// the 8 s feedback window; it never claims the phone is offline.
        /// `needsAction`: delivery holds the saved recording until the owner acts.
        enum Phase: String, Codable, Sendable {
            case recording, saving, savedOnPhone, sending, needsAction, sent, tooShort, micBusy, failed
        }

        var phase: Phase
        var startedAt: Date
        var endsAt: Date
    }

    var captureID: String
}
