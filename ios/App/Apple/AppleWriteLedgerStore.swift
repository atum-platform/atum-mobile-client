import AtumChat
import CryptoKit
import Foundation

// REQ-APPLE-INTEGRATIONS-01 Wave 3: durable home of the device's Apple write
// ledger (`AppleWriteLedger`, audit F4 §2.3 "Write state machine", plan §7.1
// P0-3, §7.2 P1-4).
//
// - JSON in the app's own Application Support container, never the App
//   Group the notification extension shares: the NSE never sees it.
// - File protection `.completeUntilFirstUserAuthentication`, excluded from
//   backup (the ledger belongs to this installation), written atomically.
// - Scoped by account (a SHA-256 of the Matrix user ID names the folder, so
//   no identifier appears in a path) and installation generation.
// - Loading runs `markInFlightAsOutcomeUnknown()` and persists at once: a
//   `pending` record that survived a killed process may or may not have
//   saved, so it becomes terminal `outcome_unknown` and is never re-run.
// - `begin` persists the `pending` record before it returns `.proceed`; if
//   that write fails nothing runs.
// - Sign-out and account deletion delete the whole `AppleSources` folder
//   (`AppleSourcesEngine.purge`), retried at launch until it succeeds.

/// Atomic, file-protected JSON files under Application Support.
enum AppleProtectedFile {
    static func defaultDirectory() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: true)
            .appendingPathComponent("AppleSources", isDirectory: true)
    }

    /// Lowercase hex SHA-256 of an account ID: a stable, path-safe folder
    /// name that does not spell out the identifier.
    static func accountFolderName(_ accountID: String) -> String {
        SHA256.hash(data: Data(accountID.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func write(_ data: Data, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var url = file
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    static func read(_ file: URL) throws -> Data? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try Data(contentsOf: file)
    }

    /// Removes a file or folder. Already absent is success; any other
    /// failure throws, so a sign-out never believes a file is gone when it
    /// is not.
    static func remove(_ url: URL) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            return
        }
    }
}

enum AppleWriteLedgerStoreError: Error, Equatable {
    /// The file exists but belongs to another account or generation, or does
    /// not decode. The store refuses to start rather than forget effects.
    case unreadable
}

@MainActor
final class AppleWriteLedgerStore {
    private struct Envelope: Codable {
        var v: Int
        var accountID: String
        var installGeneration: String
        var ledger: AppleWriteLedger
    }

    let accountID: String
    let installGeneration: String
    private(set) var ledger: AppleWriteLedger
    /// Records moved `pending → outcome_unknown` when this store loaded.
    private(set) var recoveredInFlight = 0
    /// Set by `purge()`: a write still in flight never recreates the file.
    private(set) var isPurged = false
    let file: URL

    static func folder(accountID: String, directory: URL) -> URL {
        directory.appendingPathComponent(AppleProtectedFile.accountFolderName(accountID), isDirectory: true)
    }

    /// Opens (or creates) the account's ledger for this installation
    /// generation, recovering in-flight records and persisting at once.
    init(accountID: String, installGeneration: String, directory: URL? = nil) throws {
        let root = try directory ?? AppleProtectedFile.defaultDirectory()
        self.accountID = accountID
        self.installGeneration = installGeneration
        let generationName = AppleProtectedFile.accountFolderName(installGeneration)
        file = Self.folder(accountID: accountID, directory: root)
            .appendingPathComponent("write-ledger-\(generationName).json")
        if let data = try AppleProtectedFile.read(file) {
            guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data), envelope.v == 1,
                  envelope.accountID == accountID, envelope.installGeneration == installGeneration else {
                throw AppleWriteLedgerStoreError.unreadable
            }
            ledger = envelope.ledger
        } else {
            ledger = AppleWriteLedger()
        }
        recoveredInFlight = ledger.markInFlightAsOutcomeUnknown()
        try persist()
    }

    /// Step 1 of the write state machine. `.proceed` is returned only once
    /// the `pending` record is on disk; a failed write throws, and the
    /// record stays `outcome_unknown` in memory so a retransmit never runs.
    func begin(_ request: AppleDeviceRequest, turnExpiresAt: Date, now: Date) throws -> AppleWriteLedger.Begin {
        let result = ledger.begin(request, turnExpiresAt: turnExpiresAt, now: now)
        guard result == .proceed else { return result }
        do {
            try persist()
        } catch {
            ledger.markOutcomeUnknown(effectID: request.effectID ?? "", now: now)
            throw error
        }
        return result
    }

    /// Step 4: the save returned, or the person cancelled before it.
    func finish(effectID: String, outcome: AppleWriteOutcome, now: Date) throws {
        ledger.finish(effectID: effectID, outcome: outcome, now: now)
        try persist()
    }

    /// The save threw or its result cannot be known: terminal.
    func markOutcomeUnknown(effectID: String, now: Date) throws {
        ledger.markOutcomeUnknown(effectID: effectID, now: now)
        try persist()
    }

    /// Sign-out or account deletion while this store is open.
    func purge() throws {
        markPurged()
        try AppleProtectedFile.remove(file)
    }

    /// Forgets every record and stops persisting, so a write still in
    /// flight never recreates the file; the caller removes the folder.
    func markPurged() {
        isPurged = true
        ledger.purge()
    }

    /// Sign-out or account deletion: every generation's ledger and the
    /// sources state of the account (its whole folder).
    static func purge(accountID: String, directory: URL? = nil) throws {
        try AppleProtectedFile.remove(folder(accountID: accountID, directory: try directory ?? AppleProtectedFile.defaultDirectory()))
    }

    private func persist() throws {
        guard !isPurged else { return }
        let envelope = Envelope(v: 1, accountID: accountID, installGeneration: installGeneration, ledger: ledger)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try AppleProtectedFile.write(try encoder.encode(envelope), to: file)
    }
}
