import Foundation
import MatrixRustSDK
import Network

final class ChatActionsHomeserver: @unchecked Sendable {
    static func client(endpoint: String, directory: URL? = nil, token: String = "fixture") async throws -> Client {
        var builder = ClientBuilder().homeserverUrl(url: endpoint)
            .disableWellKnownLookup(disableWellKnownLookup: true)
            .autoEnableCrossSigning(autoEnableCrossSigning: false)
            .autoEnableBackups(autoEnableBackups: false)
            .requestConfig(config: RequestConfig(retryLimit: 0, timeout: 10_000,
                                                  maxConcurrentRequests: 2, maxRetryTime: 10_000))
        if let directory {
            builder = builder.sqliteStore(config: SqliteStoreBuilder(dataPath: directory.path, cachePath: directory.path)
                .passphrase(passphrase: "fixture"))
        }
        let client = try await builder.build()
        try await client.restoreSession(session: Session(
            accessToken: token, refreshToken: nil, userId: "@me:example.test", deviceId: "PHONE",
            homeserverUrl: endpoint, oauthData: nil, slidingSyncVersion: .unstable
        ))
        return client
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "ChatActionsHomeserver")
    private var sends = [[String: Any]]()
    private var uploaded: Data?
    private var uploads = 0
    private var previews = 0
    private var registeredEvents = [String: [String: Any]]()
    private var registeredMedia = [String: Data]()

    private let dropFirstSendAcknowledgment: Bool
    private var eventIDsByTransaction = [String: String]()
    private var attempts = [String]()
    private var restoredAcceptances = 0

    init(dropFirstSendAcknowledgment: Bool = false) throws {
        self.dropFirstSendAcknowledgment = dropFirstSendAcknowledgment
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
    }

    var latestUpload: Data? { queue.sync { uploaded } }
    var uploadCount: Int { queue.sync { uploads } }
    var latestSend: [String: Any]? { queue.sync { sends.last } }
    var sendCount: Int { queue.sync { sends.count } }
    var transactionAttempts: [String] { queue.sync { attempts } }
    var acceptedBodies: [String] { queue.sync { sends.compactMap { $0["body"] as? String } } }
    var acceptedByRestoredClient: Int { queue.sync { restoredAcceptances } }
    var authenticatedPreviews: Int { queue.sync { previews } }

    func registerEvent(_ event: [String: Any], id: String) {
        queue.sync { registeredEvents[id] = event }
    }

    func registerMedia(_ bytes: Data, id: String) {
        queue.sync { registeredMedia[id] = bytes }
    }
    var mentionFlags: [String: String] {
        queue.sync {
            sends.reduce(into: [:]) { result, content in
                guard let body = content["body"] as? String else { return }
                let mentions = content["m.mentions"] as? [String: Any]
                result[body] = mentions == nil ? "absent" : (mentions?["room"] as? Bool == true ? "room" : "empty")
            }
        }
    }

    func start() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { connection.cancel(); return }
                connection.start(queue: queue)
                receive(connection, bytes: Data())
            }
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    guard let port = listener.port else {
                        continuation.resume(throwing: URLError(.cannotConnectToHost))
                        return
                    }
                    continuation.resume(returning: "http://127.0.0.1:\(port.rawValue)")
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }

    private func receive(_ connection: NWConnection, bytes: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
            guard let self, error == nil else { connection.cancel(); return }
            var request = bytes
            if let data { request.append(data) }
            if let separator = request.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: request[..<separator.lowerBound], as: UTF8.self)
                let lines = head.components(separatedBy: "\r\n")
                let length = lines.first(where: { $0.lowercased().hasPrefix("content-length:") })
                    .flatMap { Int($0.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) } ?? 0
                if request.count - separator.upperBound >= length {
                    let body = request[separator.upperBound..<(separator.upperBound + length)]
                    respond(connection, headers: lines, body: Data(body))
                    return
                }
            }
            if done || request.count > 1_000_000 { connection.cancel() }
            else { receive(connection, bytes: request) }
        }
    }

    private func respond(_ connection: NWConnection, headers: [String], body: Data) {
        let request = headers.first?.split(separator: " ") ?? []
        let path = request.dropFirst().first.map(String.init) ?? ""
        let method = request.first
        var response = [String: Any]()
        var status = "200 OK"
        if path.hasSuffix("/versions") {
            response = ["versions": ["v1.11", "v1.12"], "unstable_features": ["org.matrix.simplified_msc3575": true]]
        } else if path.contains("/sync"), method == "POST" {
            response = Self.upgradeSync
        } else if path.split(separator: "?").first?.hasSuffix("/media/config") == true {
            // Newer SDK pins read the upload limit before uploading media.
            response = ["m.upload.size": 52_428_800]
        } else if path.contains("/join/") || path.hasSuffix("/join") {
            response = ["room_id": "!fixture:example.test"]
        } else if path.split(separator: "?").first?.hasSuffix("/upload") == true,
                  path.contains("/media/"), method == "POST" {
            uploaded = body
            uploads += 1
            response = ["content_uri": "mxc://example.test/voice"]
        } else if path.contains("/download/"), path.contains("/media/") {
            let cleanPath = path.components(separatedBy: "?")[0]
            let mediaID = cleanPath.split(separator: "/").last.map(String.init)
                .flatMap(\.removingPercentEncoding)
            if let mediaID, let data = registeredMedia[mediaID] {
                reply(connection, status: status, mimeType: "application/octet-stream", body: data)
                return
            }
            if let uploaded {
                reply(connection, status: status, mimeType: "application/octet-stream", body: uploaded)
                return
            }
            status = "404 Not Found"
            response = ["errcode": "M_NOT_FOUND", "error": "Fixture media unavailable"]
        } else if path.contains("/send/m.room.message/"), method == "PUT" {
            // Matrix PUT transactions are idempotent. Commit the first event, then
            // optionally drop its response so the real SDK has to resolve the ambiguity.
            let transaction = path.components(separatedBy: "?")[0]
            attempts.append(transaction)
            if let id = eventIDsByTransaction[transaction] {
                response = ["event_id": id]
            } else if let content = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                sends.append(content)
                if headers.contains(where: { $0.lowercased() == "authorization: bearer fixture-restored" }) {
                    restoredAcceptances += 1
                }
                let id = sends.count == 1 ? "$forwarded" : "$message\(sends.count)"
                eventIDsByTransaction[transaction] = id
                response = ["event_id": id]
            } else {
                status = "400 Bad Request"
                response = ["errcode": "M_BAD_JSON"]
            }
            // A writer may retry inside the SDK before the room queue parks.
            // In the restart fixture only the restored client can receive an ACK.
            if dropFirstSendAcknowledgment && (attempts.count == 1 || headers.contains(where: {
                $0.lowercased() == "authorization: bearer fixture-writer"
            })) { connection.cancel(); return }
        } else if path.contains("/event/") {
            let eventID = Self.eventID(in: path, after: "/event/")
            if let eventID, let event = registeredEvents[eventID] {
                response = event
            } else if let content = sends.first {
                response = ["type": "m.room.message", "content": content, "sender": "@me:example.test",
                            "event_id": "$forwarded", "room_id": "!fixture:example.test", "origin_server_ts": 1]
            } else {
                status = "404 Not Found"
                response = ["errcode": "M_NOT_FOUND", "error": "Fixture event unavailable"]
            }
        } else if path.contains("/context/") {
            let eventID = Self.eventID(in: path, after: "/context/")
            if let eventID, let event = registeredEvents[eventID] {
                response = ["event": event, "events_before": [], "events_after": [], "state": [],
                            "start": "fixture-start", "end": "fixture-end"]
            } else if let content = sends.first {
                // Newer SDK pins read a single event back through /context.
                let event: [String: Any] = ["type": "m.room.message", "content": content, "sender": "@me:example.test",
                                            "event_id": "$forwarded", "room_id": "!fixture:example.test",
                                            "origin_server_ts": 1]
                response = ["event": event, "events_before": [], "events_after": [], "state": [],
                            "start": "fixture-start", "end": "fixture-end"]
            } else {
                status = "404 Not Found"
                response = ["errcode": "M_NOT_FOUND", "error": "Fixture event unavailable"]
            }
        } else if path.contains("/preview_url?"),
                  headers.contains(where: { $0.lowercased() == "authorization: bearer fixture" }) {
            previews += 1
            response = ["og:title": "Preview fixture"]
        } else if path.hasSuffix("/members") {
            response = ["chunk": []]
        } else if path.contains("/keys/upload") {
            response = ["one_time_key_counts": ["signed_curve25519": 50]]
        } else if path.contains("/keys/query") {
            response = ["device_keys": [:], "failures": [:]]
        } else {
            status = "404 Not Found"
            response = ["errcode": "M_NOT_FOUND", "error": "Fixture endpoint unavailable: \(method ?? "") \(path)"]
        }
        guard let json = try? JSONSerialization.data(withJSONObject: response) else { connection.cancel(); return }
        reply(connection, status: status, mimeType: "application/json", body: json)
    }

    private func reply(_ connection: NWConnection, status: String, mimeType: String, body: Data) {
        let head = "HTTP/1.1 \(status)\r\nContent-Type: \(mimeType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }

    private static func eventID(in path: String, after marker: String) -> String? {
        let clean = path.components(separatedBy: "?")[0]
        guard let range = clean.range(of: marker) else { return nil }
        let segment = clean[range.upperBound...].split(separator: "/").first.map(String.init)
        return segment?.removingPercentEncoding
    }

    private static var upgradeSync: [String: Any] {
        let old = "!old:example.test"
        let new = "!new:example.test"
        let me = "@me:example.test"
        func state(_ id: String, _ type: String, _ content: [String: Any], key: String = "") -> [String: Any] {
            ["type": type, "event_id": id, "state_key": key, "sender": me, "origin_server_ts": 1, "content": content]
        }
        let member = state("$joined", "m.room.member", ["membership": "join"], key: me)
        return [
            "pos": "next", "lists": ["all_rooms": ["count": 2]],
            "rooms": [
                old: ["initial": true, "name": "Old room", "timeline": [], "required_state": [
                    member, state("$old", "m.room.create", ["creator": me, "room_version": "11"]),
                    state("$tombstone", "m.room.tombstone", ["body": "", "replacement_room": new])
                ]],
                new: ["initial": true, "name": "New room", "timeline": [], "required_state": [
                    member, state("$new", "m.room.create", ["creator": me, "room_version": "11",
                                                          "predecessor": ["room_id": old, "event_id": "$old"]])
                ]]
            ]
        ]
    }
}
