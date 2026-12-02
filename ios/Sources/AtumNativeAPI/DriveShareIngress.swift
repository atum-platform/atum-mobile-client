import AtumChat
import Foundation

/// The one ranged read of `GET /atum/drive-shares/{id}/content` (§6.2). The
/// ingress keeps its own gate: the request carries the 43-character stream
/// grant in `Atum-Drive-Share-Grant` and no bearer, follows no redirect, sends
/// no cookie and caches nothing (`no-store`). It runs in the app process only.
public enum DriveShareIngress {
    public static func request(grantID: NativeID, streamGrant: String, range: Range<Int64>) throws -> URLRequest {
        _ = try checkedString(streamGrant, minimum: 43, maximum: 43, pattern: DriveShareWire.streamGrant)
        guard range.lowerBound >= 0, !range.isEmpty else { throw DriveShareFailure.invalidResponse }
        var request = URLRequest(url: DriveShareWire.contentURL(grantID: grantID),
                                 cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 30)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue(streamGrant, forHTTPHeaderField: DriveShareWire.streamGrantHeader)
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        return request
    }

    public static func fetch(grantID: NativeID, streamGrant: String, range: Range<Int64>,
                             protocolClasses: [URLProtocol.Type]? = nil) async throws -> DriveShareRangeAnswer {
        let request = try request(grantID: grantID, streamGrant: streamGrant, range: range)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 60
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        let session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw DriveShareFailure.cancelled
        } catch let error as URLError where error.code == .cancelled {
            throw DriveShareFailure.cancelled
        } catch {
            throw DriveShareFailure.unavailable
        }
        guard let http = response as? HTTPURLResponse,
              http.url?.host == DriveShareWire.ingressOrigin.host,
              Int64(data.count) <= Int64(range.count) + 65_536 else { throw DriveShareFailure.invalidResponse }
        let headers = http.allHeaderFields.reduce(into: [String: String]()) { values, pair in
            if let name = pair.key as? String, let value = pair.value as? String { values[name] = value }
        }
        return DriveShareRangeAnswer(status: http.statusCode, headers: headers, body: data)
    }

    final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }
}

/// §4.2: the prepared event goes into the room as `m.room.message` with the
/// Matrix transaction ID `atum-ds-<requestId>`, so a resend after a lost reply
/// returns the same event. The pinned SDK has no caller-supplied transaction ID
/// on its sends, so this is the session's own custody-checked PUT, as the agent
/// screen continuation does; the caller allows it only in a plain
/// (unencrypted) room, where the PUT keeps the room's own guarantees.
public enum DriveShareMatrixSend {
    public static func request(homeserver: String, accessToken: String, roomID: String,
                               transactionID: String, content: Data) throws -> URLRequest {
        guard !accessToken.isEmpty,
              (try? checkedString(transactionID, minimum: 44, maximum: 44, pattern: DriveShareWire.transaction)) != nil,
              (try? checkedString(roomID, minimum: 4, maximum: 512, pattern: DriveShareWire.roomID)) != nil,
              let object = try? JSONSerialization.jsonObject(with: content) as? [String: Any],
              ChatDriveShare.parse(content: object) != nil,
              var components = URLComponents(string: homeserver), components.scheme == "https",
              components.host?.isEmpty == false, components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              let room = roomID.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(
                  CharacterSet(charactersIn: "-._~"))) else { throw DriveShareFailure.invalidResponse }
        let base = components.percentEncodedPath
        components.percentEncodedPath = (base.hasSuffix("/") ? String(base.dropLast()) : base)
            + "/_matrix/client/v3/rooms/\(room)/send/m.room.message/\(transactionID)"
        guard let url = components.url else { throw DriveShareFailure.invalidResponse }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 27)
        request.httpMethod = "PUT"
        request.httpShouldHandleCookies = false
        request.setValue("Bearer " + accessToken, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = content
        return request
    }

    /// The event ID of a 200, or nil (nothing definitive was learned).
    public static func eventID(status: Int?, body: Data) -> String? {
        guard status == 200, body.count <= 8_192,
              let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let eventID = object["event_id"] as? String,
              (try? checkedString(eventID, minimum: 2, maximum: 512, pattern: DriveShareWire.eventID)) != nil
        else { return nil }
        return eventID
    }
}
