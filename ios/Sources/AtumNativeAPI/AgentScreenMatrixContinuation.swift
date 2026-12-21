import AtumChat
import Foundation

/// Only the live Matrix session calls this after verifying private membership
/// and that the room is unencrypted. The SDK does not yet expose this PUT
/// with a caller-supplied transaction ID.
public enum AgentScreenMatrixContinuation {
    public static func request(homeserver: String, accessToken: String, roomID: String,
                               body: String, transactionID: String) throws -> URLRequest {
        guard !body.isEmpty, AgentScreenWire.isToken(transactionID),
              roomID.first == "!", (2...512).contains(roomID.utf16.count),
              !roomID.contains(where: \.isWhitespace),
              let room = MatrixHomeserverHTTP.encodePathSegment(roomID) else {
            throw AgentScreenFailure.invalidRequest
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let payload = try encoder.encode(["msgtype": "m.text", "body": body])
        do {
            return try MatrixHomeserverHTTP.makeRequest(
                homeserver: homeserver,
                percentEncodedPath: "/_matrix/client/v3/rooms/\(room)/send/m.room.message/\(transactionID)",
                method: "PUT",
                accessToken: accessToken,
                body: payload,
                contentType: "application/json",
                timeout: 27
            )
        } catch {
            throw AgentScreenFailure.invalidRequest
        }
    }

    public static func confirm(status: Int?, body: Data) throws {
        struct Response: Decodable { let event_id: String }
        guard status == 200, body.count <= 8192,
              let response = try? JSONDecoder().decode(Response.self, from: body),
              AgentScreenAsk.isEventID(response.event_id) else { throw AgentScreenFailure.unavailable }
    }
}
