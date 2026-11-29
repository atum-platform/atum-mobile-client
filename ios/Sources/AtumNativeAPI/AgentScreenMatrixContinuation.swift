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
              var components = URLComponents(string: homeserver), components.scheme == "https",
              components.host?.isEmpty == false, components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              let room = roomID.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(
                  CharacterSet(charactersIn: "-._~"))) else { throw AgentScreenFailure.invalidRequest }

        let base = components.percentEncodedPath
        components.percentEncodedPath = (base.hasSuffix("/") ? String(base.dropLast()) : base)
            + "/_matrix/client/v3/rooms/\(room)/send/m.room.message/\(transactionID)"
        guard let url = components.url else { throw AgentScreenFailure.invalidRequest }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 27)
        request.httpMethod = "PUT"
        request.httpShouldHandleCookies = false
        request.setValue("Bearer " + accessToken, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        request.httpBody = try encoder.encode(["msgtype": "m.text", "body": body])
        return request
    }

    public static func confirm(status: Int?, body: Data) throws {
        struct Response: Decodable { let event_id: String }
        guard status == 200, body.count <= 8192,
              let response = try? JSONDecoder().decode(Response.self, from: body),
              AgentScreenAsk.isEventID(response.event_id) else { throw AgentScreenFailure.unavailable }
    }
}
