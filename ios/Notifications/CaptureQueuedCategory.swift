import Foundation
import UserNotifications

enum CaptureQueuedCategory {
    static let identifier = "capture.queued"
    static let stopIdentifier = "capture.notify.stop"
    static let captureIDKey = "capture_id"

    static func category(bundle: Bundle = .main) -> UNNotificationCategory {
        let action = UNNotificationAction(
            identifier: stopIdentifier,
            title: bundle.localizedString(forKey: stopIdentifier, value: "Stop", table: "CaptureLocalizable"),
            options: [.destructive]
        )
        return UNNotificationCategory(identifier: identifier, actions: [action], intentIdentifiers: [], options: [])
    }

    static func captureID(trustedEventJSON: String, eventID: String) -> UUID? {
        struct Event: Decodable {
            struct Content: Decodable {
                struct Marker: Decodable { let v: Int; let capture_id: String }
                let msgtype: String
                let marker: Marker?

                enum CodingKeys: String, CodingKey {
                    case msgtype
                    case marker = "io.atum.capture_queued"
                }
            }

            let event_id: String?
            let type: String
            let content: Content
        }
        guard let event = try? JSONDecoder().decode(Event.self, from: Data(trustedEventJSON.utf8)),
              event.event_id == eventID, event.type == "m.room.message", event.content.msgtype == "m.text",
              let marker = event.content.marker, marker.v == 1,
              marker.capture_id.wholeMatch(of: #/[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}/#) != nil
        else { return nil }
        return UUID(uuidString: marker.capture_id)
    }

    static func applying(_ captureID: UUID?, to notification: UNNotificationContent) -> UNNotificationContent {
        guard let captureID, let copy = notification.mutableCopy() as? UNMutableNotificationContent else {
            return notification
        }
        copy.categoryIdentifier = identifier
        copy.userInfo[captureIDKey] = captureID.uuidString.lowercased()
        return copy
    }
}
