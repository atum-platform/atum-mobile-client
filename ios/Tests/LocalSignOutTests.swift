import XCTest
import Security
@testable import AtumNativeAPI

final class LocalSignOutTests: XCTestCase {
    @MainActor
    func testNonDestructivePendingJournalAndInstallationFileExistenceChecks() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        XCTAssertFalse(fixture.coordinator.hasPendingJournal)
        XCTAssertFalse(fixture.marker.hasActiveInstallationFile())

        let installed = try fixture.marker.createForExplicitSignIn(generation: UUID())
        XCTAssertTrue(fixture.marker.hasActiveInstallationFile())
        try fixture.marker.remove(installed)
        XCTAssertFalse(fixture.marker.hasActiveInstallationFile())

        let journal = fixture.value(domain: false, recovery: false)
        try fixture.journal.save(journal)
        XCTAssertTrue(fixture.coordinator.hasPendingJournal)
        try fixture.journal.clear()
        XCTAssertFalse(fixture.coordinator.hasPendingJournal)
    }

    @MainActor
    func testConfirmedRecoverySaveReceiptIsStagedAndPurgedWithItsGeneration() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let value = fixture.value(domain: false, recovery: false, recoverySave: true)
        let receipt = try fixture.coordinator.executePrepared(value)
        XCTAssertFalse(receipt.purgePending)
        XCTAssertTrue(fixture.operations.staged.contains(.recoverySave))
        XCTAssertTrue(fixture.operations.purged.contains(.recoverySave))
    }

    @MainActor
    func testSuccessfulTransactionDeactivatesBeforePurgingAndClearsJournal() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let value = fixture.value(domain: true, recovery: true)

        let receipt = try fixture.coordinator.executePrepared(value)

        XCTAssertEqual(receipt, LocalSignOutReceipt(purgePending: false))
        XCTAssertEqual(fixture.operations.staged, value.steps)
        XCTAssertEqual(fixture.operations.purged, value.steps.reversed())
        XCTAssertTrue(fixture.operations.active.isEmpty)
        XCTAssertTrue(fixture.operations.quarantine.isEmpty)
        XCTAssertNil(try fixture.journal.load())
    }

    @MainActor
    func testEveryStagingFailureRollsBackCompletedStepsAndLeavesNoJournal() throws {
        for failed in LocalSignOutStep.allCases {
            let fixture = try Fixture()
            defer { fixture.remove() }
            let value = fixture.value(domain: true, recovery: true, recoverySave: true)
            fixture.operations.failStageOnce = failed

            XCTAssertThrowsError(try fixture.coordinator.executePrepared(value)) {
                XCTAssertEqual($0 as? LocalSignOutFailure, .storageUnavailable)
            }
            XCTAssertEqual(fixture.operations.active, Set(value.steps))
            XCTAssertTrue(fixture.operations.quarantine.isEmpty)
            XCTAssertNil(try fixture.journal.load())
        }
    }

    @MainActor
    func testInterruptedStagingResumesForwardWithoutReactivatingIdentity() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        var value = fixture.value(domain: true, recovery: false)
        let completed = Array(value.steps.prefix(2))
        for step in completed { try fixture.operations.stage(step, value) }
        value.completed = completed
        try fixture.journal.save(value)

        XCTAssertThrowsError(try fixture.coordinator.requireReadyForExplicitSignIn())
        fixture.operations.failStageOnce = .marker
        XCTAssertThrowsError(try fixture.coordinator.resumePending())
        XCTAssertThrowsError(try fixture.coordinator.requireReadyForExplicitSignIn())

        let receipt = try XCTUnwrap(fixture.coordinator.resumePending())

        XCTAssertNoThrow(try fixture.coordinator.requireReadyForExplicitSignIn())
        XCTAssertFalse(receipt.purgePending)
        XCTAssertTrue(fixture.operations.active.isEmpty)
        XCTAssertTrue(fixture.operations.quarantine.isEmpty)
        XCTAssertNil(try fixture.journal.load())
    }

    @MainActor
    func testRecoveryExitTransfersStagedGrantsBeforeRetiringInterruptedJournal() throws {
        try checkRecoveryExitTransfersStagedGrants(interruptRead: false)
    }

    @MainActor
    func testRecoveryExitKeepsUnreadableJournalPendingThenTransfersStagedGrants() throws {
        try checkRecoveryExitTransfersStagedGrants(interruptRead: true)
    }

    @MainActor
    private func checkRecoveryExitTransfersStagedGrants(interruptRead: Bool) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let marker = OIDCInstallationMarker(directory: root.appendingPathComponent("identity"))
        let installation = try marker.createForExplicitSignIn(generation: UUID())
        let journal = LocalSignOutJournalStore(directory: root.appendingPathComponent("signout"))
        let value = LocalSignOutJournal(transactionID: UUID(), installationID: installation.id,
                                       generation: installation.generation, steps: [.matrix, .domain, .store, .marker])
        let keychain = FixtureSignOutKeychain()
        let revocations = OIDCRevocationJournal(operations: keychain)
        let archive = StrandedSessionArchive(marker: marker, operations: keychain)
        let directories = MatrixStoreDirectory(root: root.appendingPathComponent("store"))
        let coordinator = LocalSignOutCoordinator(
            marker: marker, directories: directories,
            keychain: keychain, journalDirectory: journal.directory, revocations: revocations
        )
        let clients = try MASProduction.clients()
        let expiresAt = Date().addingTimeInterval(300)
        let deviceKey = Data(repeating: 42, count: 32).base64EncodedString().replacingOccurrences(of: "=", with: "")
        let matrix = MatrixCustodyRecord.Envelope(version: 1, installationID: installation.id,
            generation: installation.generation, issuer: MASProduction.issuer, subject: "fixture",
            session: MatrixStoredSession(userID: "@fixture:atum.invalid", deviceID: "FIXTURE",
                homeserver: MatrixAuthenticatedDevice.homeserver, clientID: clients.matrix,
                accessToken: "fixture-matrix-access", refreshToken: "fixture-matrix-refresh", expiresAt: expiresAt),
            passphrase: Data(repeating: 42, count: 32).base64EncodedString(),
            phase: .ready, deviceKeys: .init(curve: deviceKey, ed: deviceKey))
        let domain = OIDCDomainKeychain.Envelope(version: 1, grant: OIDCStoredGrant(
            generation: installation.generation, issuer: MASProduction.issuer, clientID: clients.domain,
            subject: "fixture", accessToken: "fixture-domain-access", refreshToken: "fixture-domain-refresh",
            expiresAt: expiresAt, phase: .ready, attempt: nil
        ), binding: nil)
        let matrixData = try JSONEncoder().encode(matrix)
        let domainData = try JSONEncoder().encode(domain)
        let quarantine = "com.atum.mobile.signout.quarantine.v1"
        for (account, accessGroup, protection, data) in [
            (value.transactionID.uuidString + ".matrix", MatrixCustodyRecord.accessGroup,
             kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, matrixData),
            (value.transactionID.uuidString + ".domain", OIDCDomainKeychain.accessGroup,
             kSecAttrAccessibleWhenUnlockedThisDeviceOnly, domainData),
            (UUID().uuidString + ".domain", OIDCDomainKeychain.accessGroup,
             kSecAttrAccessibleWhenUnlockedThisDeviceOnly, domainData)
        ] {
            XCTAssertEqual(keychain.add([
                kSecAttrService as String: quarantine,
                kSecAttrAccount as String: account,
                kSecAttrAccessGroup as String: accessGroup,
                kSecAttrAccessible as String: protection,
                kSecValueData as String: data
            ]), errSecSuccess)
        }
        try journal.save(value)
        XCTAssertThrowsError(try coordinator.resumePending(), "The missing SDK store prevents staging replay")
        XCTAssertEqual(try journal.load()?.phase, .staging)
        _ = try archive.archive(revocations: revocations, expectedInstallation: installation)
        if interruptRead {
            let file = journal.directory.appendingPathComponent("transaction-v1.json")
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
            XCTAssertThrowsError(try coordinator.archiveJournalAfterRecovery()) {
                XCTAssertEqual($0 as? LocalSignOutFailure, .storageUnavailable)
            }
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
            XCTAssertEqual(keychain.values(service: quarantine).count, 3)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            XCTAssertEqual(try journal.load()?.transactionID, value.transactionID)

            let paths = try directories.createPrepared(generation: installation.generation)
            for name in ["matrix-sdk-state.sqlite3", "matrix-sdk-crypto.sqlite3"] {
                try Data([1]).write(to: paths.data.appendingPathComponent(name))
            }
            XCTAssertThrowsError(try coordinator.resumePending())
            XCTAssertTrue(directories.hasActiveStore(generation: installation.generation))
        }
        try coordinator.archiveJournalAfterRecovery()
        XCTAssertNil(try journal.load())
        XCTAssertEqual(keychain.values(service: quarantine).count, 1)
        XCTAssertFalse(try revocations.hasPendingRevocations())

        try archive.collectRevocations(using: revocations)
        try archive.collectRevocations(using: revocations)
        let grants = try keychain.values(service: OIDCRevocationJournal.service).map { item in
            try JSONDecoder().decode(OIDCRevocationGrant.self, from: XCTUnwrap(item[kSecValueData as String] as? Data))
        }
        XCTAssertEqual(grants.count, 2)
        XCTAssertTrue(grants.contains(OIDCRevocationGrant(matrix: matrix)))
        XCTAssertTrue(grants.contains(OIDCRevocationGrant(domain.grant)))
    }

    @MainActor
    func testFinalNamespaceCheckFailureRollsBackEveryStep() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let value = fixture.value(domain: true, recovery: true)
        fixture.operations.failActiveNamespaceCheckOnce = true

        XCTAssertThrowsError(try fixture.coordinator.executePrepared(value)) {
            XCTAssertEqual($0 as? LocalSignOutFailure, .storageUnavailable)
        }
        XCTAssertEqual(fixture.operations.active, Set(value.steps))
        XCTAssertTrue(fixture.operations.quarantine.isEmpty)
        XCTAssertNil(try fixture.journal.load())
    }

    @MainActor
    func testInterruptedRollbackFinishesTheAuthorizedSignOutForward() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let value = fixture.value(domain: true, recovery: true)
        fixture.operations.failStageOnce = .store
        fixture.operations.failRollbackOnce = .domain

        let receipt = try fixture.coordinator.executePrepared(value)

        XCTAssertFalse(receipt.purgePending)
        XCTAssertTrue(fixture.operations.active.isEmpty)
        XCTAssertTrue(fixture.operations.quarantine.isEmpty)
        XCTAssertNil(try fixture.journal.load())
    }

    @MainActor
    func testPurgeFailureReturnsSignedOutAndNextLaunchFinishesIt() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let value = fixture.value(domain: false, recovery: true)
        fixture.operations.failPurgeOnce = .store

        let first = try fixture.coordinator.executePrepared(value)
        XCTAssertTrue(first.purgePending)
        XCTAssertTrue(fixture.operations.active.isEmpty)
        XCTAssertNotNil(try fixture.journal.load())
        XCTAssertNoThrow(try fixture.coordinator.requireReadyForExplicitSignIn())

        let second = try XCTUnwrap(fixture.coordinator.resumePending())
        XCTAssertFalse(second.purgePending)
        XCTAssertTrue(fixture.operations.quarantine.isEmpty)
        XCTAssertNil(try fixture.journal.load())
    }
}

private extension LocalSignOutTests {
    @MainActor
    final class Fixture {
        let directory: URL
        let marker: OIDCInstallationMarker
        let stores: MatrixStoreDirectory
        let operations: Operations
        let coordinator: LocalSignOutCoordinator
        let journal: LocalSignOutJournalStore

        init() throws {
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("local-sign-out-tests-" + UUID().uuidString,
                                        isDirectory: true)
            let markerDirectory = directory.appendingPathComponent("marker", isDirectory: true)
            marker = OIDCInstallationMarker(directory: markerDirectory)
            let storeRoot = directory.appendingPathComponent("store", isDirectory: true)
            stores = MatrixStoreDirectory(root: storeRoot)
            operations = Operations()
            let journalDirectory = directory.appendingPathComponent("journal", isDirectory: true)
            journal = LocalSignOutJournalStore(directory: journalDirectory)
            coordinator = LocalSignOutCoordinator(marker: marker, directories: stores,
                                                   operations: operations,
                                                   journalDirectory: journalDirectory)
        }

        func value(domain: Bool, recovery: Bool, recoverySave: Bool = false) -> LocalSignOutJournal {
            let value = LocalSignOutJournal(transactionID: UUID(), installationID: UUID(),
                                            generation: UUID(),
                                            steps: LocalSignOutStep.plan(domainPresent: domain,
                                                                         recoveryPresent: recovery,
                                                                         recoverySavePresent: recoverySave))
            operations.reset(value.steps)
            return value
        }

        func remove() { try? FileManager.default.removeItem(at: directory) }
    }

    @MainActor
    final class Operations: LocalSignOutOperations {
        var active = Set<LocalSignOutStep>()
        var quarantine = Set<LocalSignOutStep>()
        var staged = [LocalSignOutStep]()
        var purged = [LocalSignOutStep]()
        var failStageOnce: LocalSignOutStep?
        var failPurgeOnce: LocalSignOutStep?
        var failRollbackOnce: LocalSignOutStep?
        var failActiveNamespaceCheckOnce = false

        func reset(_ steps: [LocalSignOutStep]) {
            active = Set(steps); quarantine = []; staged = []; purged = []
        }

        func preflight(_ value: LocalSignOutJournal) throws {
            try value.validate()
            guard active == Set(value.steps), quarantine.isEmpty else {
                throw LocalSignOutFailure.storageUnavailable
            }
        }

        func stage(_ step: LocalSignOutStep, _: LocalSignOutJournal) throws {
            if failStageOnce == step {
                failStageOnce = nil
                throw LocalSignOutFailure.storageUnavailable
            }
            if !active.contains(step), quarantine.contains(step) { return }
            guard active.remove(step) != nil, quarantine.insert(step).inserted else {
                throw LocalSignOutFailure.storageUnavailable
            }
            staged.append(step)
        }

        func rollback(_ step: LocalSignOutStep, _: LocalSignOutJournal) throws {
            if failRollbackOnce == step {
                failRollbackOnce = nil
                throw LocalSignOutFailure.storageUnavailable
            }
            if active.contains(step), !quarantine.contains(step) { return }
            guard quarantine.remove(step) != nil else { return }
            active.insert(step)
        }

        func purge(_ step: LocalSignOutStep, _: LocalSignOutJournal) throws {
            if failPurgeOnce == step {
                failPurgeOnce = nil
                throw LocalSignOutFailure.storageUnavailable
            }
            quarantine.remove(step)
            purged.append(step)
        }

        func archiveStagedGrants(_: LocalSignOutJournal) {
            XCTFail("This fixture does not have a revocation journal")
        }

        func activeNamespaceIsEmpty(_: LocalSignOutJournal) throws -> Bool {
            if failActiveNamespaceCheckOnce {
                failActiveNamespaceCheckOnce = false
                throw LocalSignOutFailure.storageUnavailable
            }
            return active.isEmpty
        }
    }
}

