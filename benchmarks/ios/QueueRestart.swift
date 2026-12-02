import Darwin
import Foundation
import MatrixRustSDK

/// Separate simulator processes share only a loopback homeserver and a disposable SQLite store.
@main
private enum QueueRestart {
    private enum Failure: Error {
        case arguments, timeout, endedEarly, unexpectedDelivery
    }

    private static let messages = ["Queued before exit 1", "Queued before exit 2"]

    static func main() async {
        do {
            try await run()
        } catch {
            let role = CommandLine.arguments.dropFirst().first ?? "unknown"
            FileHandle.standardError.write(Data("Queue restart \(role) failed: \(error)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    @MainActor private static func run() async throws {
        guard CommandLine.arguments.count == 3 else { throw Failure.arguments }
        let directory = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let endpointFile = directory.appendingPathComponent("endpoint")
        let delivered = directory.appendingPathComponent("delivered")
        let finished = directory.appendingPathComponent("finished")
        if CommandLine.arguments[1] == "server" {
            let server = try ChatActionsHomeserver()
            let endpoint = try await server.start()
            defer { server.stop() }
            try Data(endpoint.utf8).write(to: endpointFile, options: .atomic)
            try await until({ server.sendCount >= messages.count }, unlessFinished: { exists(finished) })
            try Data().write(to: delivered, options: .atomic)
            try await until { exists(finished) }
            guard server.acceptedBodies == messages, server.acceptedByRestoredClient == messages.count,
                  server.transactionAttempts.count == messages.count,
                  Set(server.transactionAttempts).count == messages.count else { throw Failure.unexpectedDelivery }
            print("Restored client delivered both messages in order using exactly two distinct transactions.")
            return
        }

        try await until { exists(endpointFile) }
        let endpoint = try String(contentsOf: endpointFile, encoding: .utf8)
        let store = directory.appendingPathComponent("store", isDirectory: true)
        switch CommandLine.arguments[1] {
        case "write":
            let client = try await ChatActionsHomeserver.client(endpoint: endpoint, directory: store, token: "fixture-writer")
            let room = try await client.joinRoomById(roomId: "!fixture:example.test")
            let timeline = try await room.timeline()
            await client.enableAllSendQueues(enable: false)
            for text in messages {
                let content = try messageEventContentNew(msgtype: .text(content: .init(body: text, formatted: nil)))
                _ = try await timeline.send(msg: content)
            }
            // Terminate while all SDK handles are live. A normal return can close SQLite cleanly.
            withExtendedLifetime((client, room, timeline)) { _exit(EXIT_SUCCESS) }
        case "restore":
            let client = try await ChatActionsHomeserver.client(endpoint: endpoint, directory: store, token: "fixture-restored")
            await client.enableAllSendQueues(enable: true)
            try await until { exists(delivered) }
            try await client.pause()
        default:
            throw Failure.arguments
        }
    }

    private static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    @MainActor private static func until(_ condition: () -> Bool, unlessFinished: () -> Bool = { false }) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(60))
        while !condition() {
            if unlessFinished() { throw Failure.endedEarly }
            guard ContinuousClock.now < deadline else { throw Failure.timeout }
            try await Task.sleep(for: .milliseconds(25))
        }
    }
}
