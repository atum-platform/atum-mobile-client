import Foundation
import XCTest
@testable import AtumNativeAPI

private typealias Location = WorkGraftStorageLocation
private typealias Step = WorkGraftCleanupMarker.Step

// Synthetic service, tag and paths stand in for the artifact's device inventory.
private let fixture = """
{
  "keychainKeys": [
    "t3code.connection-catalog.v1", "t3code.connections", "t3code.cloud.dpop-proof-key",
    "t3code.cloud.relay-access-tokens", "t3code.preferences", "t3code.preferences.fallback",
    "t3code.agent-awareness.device-id", "t3code.analytics.device-id",
    "t3code.agent-awareness.registration", "t3code.recent-thread-shortcuts"
  ],
  "keychainServices": ["work.securestore"],
  "keychainTags": ["T3DpopKeys"],
  "sqliteDatabase": "Documents/SQLite/t3code-client.db",
  "draftDirectories": ["Documents/composer-drafts", "Documents/pull-request-drafts"],
  "attachmentDirectories": ["Documents/t3-composer-attachments", "Library/Caches/downloads"],
  "temporaryUploadPatterns": ["tmp/t3-upload-*"],
  "outboxDirectories": ["Documents/thread-outbox"],
  "outboxFiles": ["Documents/thread-triage-outbox.json"],
  "previewDirectories": ["Library/Caches/t3-composer-previews", "Library/Caches/local-previews"],
  "diagramDirectories": ["Library/Caches/t3-diagrams"],
  "pdfDirectories": ["Library/Caches/pdf"],
  "imageVideoDirectories": ["Library/Caches/images", "Library/Caches/videos"],
  "otherFiles": ["Documents/voice-audio-grant-id", "tmp/t3-diff-highlight-trace.jsonl"],
  "otherDirectories": ["Documents/incoming-share"],
  "tunnelCookieOrigins": ["https://mac.atumplatform.com"],
  "urlCacheSince": "firstWorkMount"
}
"""

private let firstMount = Date(timeIntervalSince1970: 1_700_000_000)
private let baselinePrefixes: [Location] = WorkGraftStorageManifest.verifiedTemporaryPrefixes.map(Location.temporaryPrefix)
private let macA = "https://mac-a.atumplatform.com"
private let macB = "https://mac-b.atumplatform.com"
private let ownerA = UUID()
private let ownerB = UUID()

private func access(_ owner: UUID? = ownerA, relay: Bool = true, beta: Bool = true,
                    signingOut: Bool = false, fenced: Bool = false) -> WorkGraftAccess {
    WorkGraftAccess(ownerToken: owner, workRelayEntitled: relay, betaEnabled: beta,
                    signOutInProgress: signingOut, accountAccessFenced: fenced)
}

private enum Event: Equatable {
    case readMarker, readFence, saveFence, clearFence, mark(Step), clearMarker
    case initialize, initializeInstance, invalidate(UInt64), stop(UInt64), detach, dispose
    case manifest, remove(Location), verify(Location)
}

private struct Disk {
    var marker: WorkGraftCleanupMarker?
    var fence: WorkGraftFence? = .init(ownerToken: ownerA, firstWorkMount: firstMount)
    var entries: Set<Location> = [.keychainService("work.securestore"), .keychainTag("T3DpopKeys"),
                                  .file("Documents/SQLite/t3code-client.db-wal"),
                                  .directory("Documents/thread-outbox"), .urlCache(since: firstMount)]
}

@MainActor
private final class Host: WorkGraftRuntime, WorkGraftBridge, WorkGraftMarkerStore, WorkGraftNativeStorage {
    enum Fault: Error { case io, errSecInteractionNotAllowed }

    var disk = Disk()
    var events: [Event] = []
    var snapshots: [(Event, Disk)] = []
    var fail: Event?
    var lockedKeychain = false
    var residue: Location?
    var json = fixture
    var hangJS = false
    var acknowledge: (@Sendable () -> Void)?
    var started: (@MainActor () -> Void)?

    func process(relaunch: Bool = false) -> WorkGraftLifecycle {
        WorkGraftLifecycle(runtime: self, bridge: self, store: self, storage: self,
                           requiresRelaunchAfterDisposal: relaunch) {
            try self.record(.manifest)
            return Data(self.json.utf8)
        }
    }

    func resetTrace() {
        events = []
        snapshots = []
    }

    private func record(_ event: Event, change: (inout Disk) -> Void = { _ in }) throws {
        events.append(event)
        if event == fail { throw Fault.io }
        change(&disk)
        snapshots.append((event, disk))
    }

    func initialize() { events.append(.initialize) }
    func initializeInstance() { events.append(.initializeInstance) }
    func detachViewController() throws { try record(.detach) }
    func cleanupPreviousInstance() throws { try record(.dispose) }
    func invalidateGeneration(_ generation: UInt64) { try? record(.invalidate(generation)) }

    func requestTeardown(generation: UInt64, completion: @escaping @Sendable () -> Void) throws {
        try record(.stop(generation))
        acknowledge = completion
        started?()
        if !hangJS { completion() }
    }

    func hasMarker() throws -> Bool {
        try record(.readMarker)
        return disk.marker != nil
    }

    func saveMarker(_ marker: WorkGraftCleanupMarker) throws {
        try record(.mark(marker.step)) { $0.marker = marker }
    }

    func clearMarker() throws { try record(.clearMarker) { $0.marker = nil } }

    func loadFence() throws -> WorkGraftFence? {
        try record(.readFence)
        return disk.fence
    }

    func saveFence(_ fence: WorkGraftFence?) throws {
        try record(fence == nil ? .clearFence : .saveFence) { $0.fence = fence }
    }

    func remove(_ location: Location) async throws {
        if lockedKeychain, case .keychainService = location { throw Fault.errSecInteractionNotAllowed }
        try record(.remove(location)) { disk in
            if location != residue { disk.entries.remove(location) }
        }
    }

    func isEmpty(_ location: Location) async throws -> Bool {
        try record(.verify(location))
        if lockedKeychain, case .keychainService = location { throw Fault.errSecInteractionNotAllowed }
        return !disk.entries.contains(location)
    }

    var removals: [Location] {
        events.compactMap { if case .remove(let value) = $0 { value } else { nil } }
    }

    var verifications: [Location] {
        events.compactMap { if case .verify(let value) = $0 { value } else { nil } }
    }
}

private func withPatterns(_ patterns: [String]) -> String {
    let list = patterns.map { "\"\($0)\"" }.joined(separator: ", ")
    return fixture.replacingOccurrences(of: "\"temporaryUploadPatterns\": [\"tmp/t3-upload-*\"]",
                                        with: "\"temporaryUploadPatterns\": [\(list)]")
}

@MainActor
final class WorkGraftLifecycleTests: XCTestCase {
    private func expectMount(_ lifecycle: WorkGraftLifecycle, _ binding: WorkGraftAccess = access(),
                             succeeds: Bool = true, file: StaticString = #filePath, line: UInt = #line) async {
        let result = await lifecycle.mount(binding)
        XCTAssertEqual(result, succeeds, file: file, line: line)
        if succeeds {
            XCTAssertEqual(lifecycle.state, .ready(generation: lifecycle.generation,
                                                   ownerToken: binding.ownerToken!.uuidString),
                           file: file, line: line)
        }
    }

    func testAccountSwitchAndRemountRespectFirstLoadAndGeneration() async {
        let host = Host()
        let life = host.process()
        XCTAssertFalse(life.hasInitializedOnce)
        await expectMount(life)
        await expectMount(life)
        XCTAssertTrue(life.hasInitializedOnce)
        XCTAssertTrue(life.accepts(generation: 0))
        await expectMount(life, access(ownerB))
        XCTAssertFalse(life.accepts(generation: 0))
        XCTAssertTrue(life.accepts(generation: 1))
        XCTAssertEqual(host.disk.fence?.ownerToken, ownerB)
        await expectMount(life, access())
        XCTAssertEqual(life.generation, 2)
        XCTAssertEqual(host.events.filter { [.initialize, .initializeInstance, .detach, .dispose].contains($0) },
                       [.initialize, .detach, .dispose, .initializeInstance, .detach, .dispose, .initializeInstance])
    }

    func testRecoveryInterruptionPreservesOutboxAcrossColdLaunchOnlyForItsOwner() async throws {
        let host = Host()
        let life = host.process()
        await expectMount(life)
        host.disk.entries.insert(.directory("Documents/composer-drafts"))
        let before = host.disk.entries
        let pending = try XCTUnwrap(life.beginSignOutPreflight(owner: ownerA))
        XCTAssertFalse(life.accepts(generation: 0))
        XCTAssertNil(host.disk.marker)
        await pending.value
        XCTAssertEqual(life.state, .absent)
        XCTAssertEqual(host.disk.entries, before)
        XCTAssertEqual(host.disk.fence?.ownerToken, ownerA)
        let relaunched = host.process()
        await expectMount(relaunched)
        XCTAssertEqual(host.disk.entries, before)
        await expectMount(relaunched, access(ownerB))
        XCTAssertTrue(host.disk.entries.isEmpty)
        XCTAssertEqual(host.disk.fence?.ownerToken, ownerB)
    }

    func testCommitWhileRelaunchRequiredStillOwesCleanup() async throws {
        let host = Host()
        let life = host.process(relaunch: true)
        await expectMount(life)
        let pause = try XCTUnwrap(life.beginSignOutPreflight(owner: ownerA))
        await pause.value
        XCTAssertEqual(life.state, .locked(.relaunchRequired))
        XCTAssertNil(host.disk.marker)
        await life.teardown(reason: .signOut).value
        XCTAssertNotNil(host.disk.marker)
        let next = host.process()
        await next.retryCleanup(on: .launch)
        XCTAssertNil(host.disk.marker)
        XCTAssertNil(host.disk.fence)
        XCTAssertTrue(host.disk.entries.isEmpty)
    }

    func testTeardownIsOrderedAndCoversAllNativeLocations() async throws {
        let host = Host()
        let life = host.process()
        await expectMount(life)
        host.resetTrace()
        let work = life.teardown(reason: .signOut)
        XCTAssertEqual(life.state, .tearingDown(generation: 1))
        XCTAssertEqual(host.events, [.invalidate(0), .mark(.stopJS)])
        XCTAssertFalse(life.accepts(generation: 0))
        await work.value
        XCTAssertEqual(life.state, .absent)
        // Manifest was cached on mount, so teardown does not re-read manifestData().
        XCTAssertEqual(host.events.prefix(8), [.invalidate(0), .mark(.stopJS), .stop(0), .mark(.disposeRuntime),
                                               .detach, .dispose, .mark(.wipe), .readFence])
        XCTAssertEqual(host.events.suffix(3), [.mark(.clear), .clearFence, .clearMarker])
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(fixture.utf8)) as? [String: Any])
        let keys = try XCTUnwrap(json["keychainKeys"] as? [String])
        var expected = Set(keys.map(Location.keychainKey))
        expected.formUnion([.keychainService("work.securestore"), .keychainTag("T3DpopKeys"),
                            .tunnelCookies(URL(string: "https://mac.atumplatform.com")!), .urlCache(since: firstMount)])
        // The Phase 0 prefixes are wiped even though this manifest names only tmp/t3-upload-*.
        expected.formUnion(baselinePrefixes)
        for (name, value) in json {
            if name.hasSuffix("Directories") {
                expected.formUnion(try XCTUnwrap(value as? [String]).map(Location.directory))
            } else if name.hasSuffix("Files") {
                expected.formUnion(try XCTUnwrap(value as? [String]).map(Location.file))
            }
        }
        for suffix in ["", "-wal", "-shm", "-journal"] {
            expected.insert(.file("Documents/SQLite/t3code-client.db" + suffix))
        }
        XCTAssertEqual(Set(host.removals), expected)
        XCTAssertEqual(host.removals.count, expected.count, "every location is removed exactly once")
        XCTAssertEqual(host.verifications, host.removals)
        XCTAssertEqual(host.events[8 + expected.count], .mark(.verify))
        XCTAssertTrue(host.disk.entries.isEmpty)
        XCTAssertNil(host.disk.marker)
        XCTAssertNil(host.disk.fence)
    }

    func testAccessLossSynchronouslyFencesMountedWork() async {
        for denied in [access(nil), access(relay: false), access(beta: false),
                       access(signingOut: true), access(fenced: true)] {
            let host = Host()
            let life = host.process()
            await expectMount(life)
            let cleanup = life.accessChanged(denied)
            XCTAssertEqual(life.generation, 1)
            XCTAssertFalse(life.accepts(generation: 0))
            XCTAssertEqual(host.disk.marker?.pending, true)
            await cleanup?.value
            XCTAssertTrue(host.disk.entries.isEmpty)
            XCTAssertEqual(life.state, .absent)
            await expectMount(life, denied, succeeds: false)
            XCTAssertFalse(host.events.contains(.initializeInstance))
        }
    }

    func testSignOutOvertakesSwitchWhileJSIsStopping() async {
        let host = Host()
        let life = host.process()
        await expectMount(life)
        host.hangJS = true
        let switching = Task { await life.mount(access(ownerB)) }
        await withCheckedContinuation { continuation in
            host.started = { continuation.resume() }
        }
        await expectMount(life, access(ownerB), succeeds: false)
        let signOut = life.teardown(reason: .signOut)
        XCTAssertEqual(life.generation, 2)
        host.acknowledge?()
        await signOut.value
        let mounted = await switching.value
        XCTAssertFalse(mounted)
        XCTAssertEqual(life.state, .absent)
        XCTAssertEqual(host.events.filter { $0 == .dispose }.count, 1)
        XCTAssertFalse(host.events.contains(.initializeInstance))
    }

    func testUnresponsiveJSIsBoundedAndLateAcknowledgementHarmless() async {
        let host = Host()
        let life = host.process()
        await expectMount(life)
        host.hangJS = true
        let started = ContinuousClock.now
        await life.teardown(reason: .signOut).value
        let elapsed = started.duration(to: .now)
        XCTAssertGreaterThanOrEqual(elapsed, .milliseconds(490))
        XCTAssertLessThan(elapsed, .seconds(2))
        XCTAssertTrue(host.disk.entries.isEmpty)
        await expectMount(life, access(ownerB))
        host.acknowledge?()
        host.acknowledge?()
        XCTAssertTrue(life.accepts(generation: 1))
    }

    func testThrownJSStopDoesNotBlockNativeWipe() async {
        let host = Host()
        let life = host.process()
        await expectMount(life)
        host.fail = .stop(0)
        await life.teardown(reason: .signOut).value
        XCTAssertEqual(life.state, .absent)
        XCTAssertTrue(host.events.contains(.dispose))
        XCTAssertTrue(host.disk.entries.isEmpty)
        XCTAssertNil(host.disk.marker)
    }

    func testLockedKeychainBlocksEveryAccountUntilProtectedDataRetry() async {
        let host = Host()
        let life = host.process()
        await expectMount(life)
        host.lockedKeychain = true
        await life.teardown(reason: .signOut).value
        XCTAssertEqual(host.disk.entries, [.keychainService("work.securestore")])
        for owner in [ownerA, ownerB] {
            await expectMount(life, access(owner), succeeds: false)
            XCTAssertEqual(life.state, .locked(.cleanupPending))
            XCTAssertNotNil(host.disk.marker)
        }
        XCTAssertFalse(host.events.contains(.initializeInstance))
        host.lockedKeychain = false
        await life.retryCleanup(on: .protectedDataDidBecomeAvailable)
        XCTAssertEqual(life.state, .absent)
        XCTAssertTrue(host.disk.entries.isEmpty)
        await expectMount(life, access(ownerB))
    }

    func testFailureAtEachMandatoryStepPreservesMarkerUntilRetry() async {
        let failures: [Event] = [.detach, .dispose, .mark(.wipe),
                                 .readFence, .mark(.verify), .mark(.clear),
                                 .clearFence, .clearMarker]
        for fault in failures {
            let host = Host()
            let life = host.process()
            await expectMount(life)
            host.fail = fault
            await life.teardown(reason: .signOut).value
            XCTAssertEqual(life.state, .locked(.cleanupPending), "\(fault)")
            XCTAssertEqual(host.disk.marker?.pending, true, "\(fault)")
            XCTAssertFalse(life.accepts(generation: 0))
            await expectMount(life, access(ownerB), succeeds: false)
            XCTAssertFalse(host.events.contains(.initializeInstance))
            host.fail = nil
            await life.retryCleanup(on: .foreground)
            XCTAssertEqual(life.state, .absent)
            XCTAssertNil(host.disk.marker)
            XCTAssertTrue(host.disk.entries.isEmpty)
            await expectMount(life, access(ownerB))
        }
    }

    func testInitialMarkerFailureStillDisposesRuntimeButSkipsWipe() async {
        let host = Host()
        let life = host.process()
        await expectMount(life)
        host.resetTrace()
        host.fail = .mark(.stopJS)
        await life.teardown(reason: .signOut).value
        XCTAssertEqual(life.state, .locked(.cleanupPending))
        XCTAssertEqual(host.events, [.invalidate(0), .mark(.stopJS), .mark(.stopJS), .stop(0), .detach, .dispose])
        XCTAssertTrue(host.removals.isEmpty)
        XCTAssertNil(host.disk.marker)
        XCTAssertEqual(host.disk.fence?.ownerToken, ownerA)
        await expectMount(life, access(ownerB), succeeds: false)
        XCTAssertFalse(host.events.contains(.initializeInstance))
        host.fail = nil
        await life.retryCleanup(on: .foreground)
        XCTAssertEqual(host.events.filter { $0 == .dispose }.count, 1)
        XCTAssertTrue(host.disk.entries.isEmpty)
        XCTAssertEqual(life.state, .absent)
        await expectMount(life, access(ownerB))
    }

    func testFailedDisposeStepWriteStillReleasesRuntime() async {
        let host = Host()
        let life = host.process()
        await expectMount(life)
        host.fail = .mark(.disposeRuntime)
        await life.teardown(reason: .signOut).value
        XCTAssertTrue(host.events.contains(.dispose))
        XCTAssertEqual(life.state, .absent)
        XCTAssertTrue(host.disk.entries.isEmpty)
        XCTAssertNil(host.disk.marker)
    }

    func testRemovalReadErrorsAndSilentResidueAtEveryLocation() async {
        let reference = Host()
        await reference.process().teardown(reason: .signOut).value
        let inventory = reference.removals
        XCTAssertFalse(inventory.isEmpty)
        for target in inventory {
            for fault: Event? in [.remove(target), .verify(target), nil] {
                let host = Host()
                host.disk.entries.insert(target)
                let life = host.process()
                await expectMount(life)
                host.fail = fault
                if fault == nil { host.residue = target }
                await life.teardown(reason: .signOut).value
                XCTAssertEqual(life.state, .locked(.cleanupPending), "\(target)")
                XCTAssertNotNil(host.disk.marker)
                XCTAssertEqual(host.removals, inventory)
                XCTAssertEqual(host.verifications, inventory)
                host.fail = nil
                host.residue = nil
                await expectMount(life, access(ownerB))
                XCTAssertTrue(host.disk.entries.isEmpty)
                XCTAssertNil(host.disk.marker)
            }
        }
    }

    func testCrashAfterEveryStepReplaysBeforeInitialization() async throws {
        let host = Host()
        let life = host.process()
        await expectMount(life)
        host.resetTrace()
        await life.teardown(reason: .signOut).value
        XCTAssertEqual(host.snapshots.first?.0, .invalidate(0))
        XCTAssertEqual(host.snapshots.last?.0, .clearMarker)
        for (event, snapshot) in host.snapshots {
            let next = Host()
            next.disk = snapshot
            let fresh = next.process()
            // Before the first durable write, the owner mismatch protects B.
            // Once marked, even the same account cannot bypass recovery.
            if event != .invalidate(0) && event != .clearMarker {
                XCTAssertEqual(snapshot.marker?.pending, true, "\(event)")
            }
            let owner = snapshot.marker == nil ? ownerB : ownerA
            await expectMount(fresh, access(owner))
            let cleared = try XCTUnwrap(next.events.firstIndex(of: .clearMarker))
            let initialized = try XCTUnwrap(next.events.firstIndex(of: .initialize))
            XCTAssertLessThan(cleared, initialized, "\(event)")
            XCTAssertFalse(next.events.contains(.initializeInstance))
            XCTAssertFalse(next.events.contains(.dispose))
            XCTAssertTrue(next.disk.entries.isEmpty, "\(event)")
            XCTAssertNil(next.disk.marker)
        }
    }

    func testObserverSwitchWithHiddenTabInvalidatesAndDoesNotAutoMount() async {
        let host = Host()
        let life = host.process()
        XCTAssertNil(life.accessChanged(access()))
        let operation = life.accessChanged(access(ownerB))
        XCTAssertEqual(life.state, .tearingDown(generation: 1))
        await operation?.value
        XCTAssertEqual(life.state, .absent)
        XCTAssertTrue(host.disk.entries.isEmpty)
        XCTAssertFalse(host.events.contains(.initialize))
        await expectMount(life, access(ownerB))
        XCTAssertNil(life.accessChanged(access(ownerB)))
        let switchBack = life.accessChanged(access())
        XCTAssertFalse(life.accepts(generation: 1))
        await switchBack?.value
        XCTAssertEqual(life.state, .absent)
        XCTAssertTrue(host.events.contains(.dispose))
    }

    func testLaunchFenceMismatchMustCleanBeforeFirstInitialize() async {
        let host = Host()
        let life = host.process()
        host.lockedKeychain = true
        await expectMount(life, access(ownerB), succeeds: false)
        XCTAssertEqual(life.state, .locked(.cleanupPending))
        XCTAssertFalse(host.events.contains(.initialize))
        XCTAssertEqual(host.disk.fence?.ownerToken, ownerA)
        host.lockedKeychain = false
        await life.retryCleanup(on: .launch)
        XCTAssertTrue(host.disk.entries.isEmpty)
        XCTAssertNil(host.disk.fence)
        XCTAssertFalse(host.events.contains(.initialize))
        await expectMount(life, access(ownerB))
        XCTAssertEqual(host.disk.fence?.ownerToken, ownerB)
        XCTAssertTrue(host.events.contains(.initialize))
    }

    func testMissingFenceCannotAdoptSurvivingKeychainEntries() async {
        let host = Host()
        host.disk.fence = nil
        host.disk.entries = [.keychainService("work.securestore")]
        let life = host.process()
        await expectMount(life)
        XCTAssertTrue(host.disk.entries.isEmpty)
        XCTAssertEqual(host.disk.fence?.ownerToken, ownerA)
        XCTAssertFalse(host.removals.contains { if case .urlCache = $0 { true } else { false } })
    }

    func testMatchingOwnerReusesOriginalCutoffAcrossLaunches() async throws {
        let host = Host()
        let token = WorkGraftAccess.newOwnerToken()
        XCTAssertNotEqual(token, WorkGraftAccess.newOwnerToken())
        host.disk.entries = []
        host.disk.fence = nil
        await expectMount(host.process(), access(token))
        let fence = try XCTUnwrap(host.disk.fence)
        XCTAssertEqual(fence.ownerToken, token)
        host.resetTrace()
        let next = host.process()
        await expectMount(next, access(token))
        XCTAssertTrue(host.removals.isEmpty)
        XCTAssertEqual(host.disk.fence, fence)
        await next.teardown(reason: .signOut).value
        XCTAssertTrue(host.removals.contains(.urlCache(since: fence.firstWorkMount)))
    }

    func testRelaunchPolicyKeepsDisposalPendingUntilNextProcess() async {
        let host = Host()
        let life = host.process(relaunch: true)
        await expectMount(life)
        await life.teardown(reason: .signOut).value
        XCTAssertEqual(life.state, .locked(.relaunchRequired))
        XCTAssertEqual(host.disk.marker?.step, .disposeRuntime)
        XCTAssertTrue(host.events.contains(.dispose))
        for trigger: WorkGraftRetryTrigger in [.launch, .foreground, .protectedDataDidBecomeAvailable, .beforeMount] {
            await life.retryCleanup(on: trigger)
        }
        await life.teardown(reason: .accountSwitch).value
        await expectMount(life, access(ownerB), succeeds: false)
        XCTAssertTrue(host.removals.isEmpty)
        XCTAssertFalse(host.events.contains(.initializeInstance))
        let next = host.process(relaunch: true)
        await next.retryCleanup(on: .launch)
        XCTAssertNil(host.disk.marker)
        XCTAssertTrue(host.disk.entries.isEmpty)
        await expectMount(next, access(ownerB))
        XCTAssertEqual(host.events.filter { $0 == .initialize }.count, 2)
    }

    func testMissingOrMalformedManifestNeverInitializesOrClearsPending() async {
        for invalid in [nil, "", "{}", "{", fixture.replacingOccurrences(of: "T3DpopKeys", with: ""),
                        fixture.replacingOccurrences(of: "t3code.connections", with: "unknown"),
                        fixture.replacingOccurrences(of: "Documents/incoming-share", with: "Documents/../App"),
                        fixture.replacingOccurrences(of: "tmp/t3-upload-*", with: "tmp/*"),
                        fixture.replacingOccurrences(of: "\"tmp/t3-upload-*\"", with: "\"Library/Caches/t3-upload-*\""),
                        withPatterns(["tmp/t3-upload-*", "t3-save-*"]),
                        withPatterns(["tmp/t3-upload-*", "tmp/../t3-save-*"]),
                        withPatterns(["tmp/t3-upload-*", "tmp/sub/t3-save-*"]),
                        withPatterns(["tmp/t3-upload-*", "tmp/t3-save-"]),
                        withPatterns(["tmp/t3-upload-*", "tmp/t3-*-*"]),
                        withPatterns(["tmp/t3-upload-*", "tmp/t3-*"]),
                        withPatterns(["tmp/t3-upload-*", "tmp/cache-*"]),
                        withPatterns(["tmp/t3-upload-*", "Library/Preferences/t3-save-*"]),
                        withPatterns(["tmp/t3-upload-*", "tmp/t3-sa\\u0000ve-*"]),
                        fixture.replacingOccurrences(of: "https://mac.atumplatform.com", with: "https://a:b" + "@" + "mac.atumplatform.com"),
                        fixture.replacingOccurrences(of: "https://mac.atumplatform.com", with: "https://mac.example.test"),
                        fixture.replacingOccurrences(of: "https://mac.atumplatform.com", with: "http://mac.atumplatform.com"),
                        fixture.replacingOccurrences(of: "https://mac.atumplatform.com", with: "https://mac.atumplatform.com/x"),
                        fixture.replacingOccurrences(of: "https://mac.atumplatform.com", with: "https://mac.atumplatform.com:8443"),
                        fixture.replacingOccurrences(of: "https://mac.atumplatform.com", with: "https://atumplatform.com"),
                        fixture.replacingOccurrences(of: "firstWorkMount", with: "now")] {
            let host = Host()
            let life = host.process()
            if let invalid { host.json = invalid } else { host.fail = .manifest }
            await expectMount(life, succeeds: false)
            XCTAssertEqual(life.state, .locked(.cleanupPending))
            XCTAssertNotNil(host.disk.marker)
            XCTAssertFalse(host.events.contains(.initialize))
            XCTAssertTrue(host.removals.isEmpty)
            host.json = fixture
            host.fail = nil
            await expectMount(life)
            XCTAssertTrue(host.disk.entries.isEmpty)
        }
    }

    func testUnreadableMarkerOrFenceAndFailedBindingPreventInitialization() async {
        for event: Event in [.readMarker, .readFence, .saveFence] {
            let host = Host()
            let life = host.process()
            host.fail = event
            await expectMount(life, access(ownerB), succeeds: false)
            XCTAssertFalse(host.events.contains(.initialize))
            XCTAssertEqual(life.state, .locked(.cleanupPending))
            XCTAssertEqual(host.disk.marker?.pending, true)
            host.fail = nil
            await expectMount(life, access(ownerB))
            XCTAssertTrue(host.disk.entries.isEmpty)
        }
    }

    // MARK: - P1-G storage-schema parity (Phase 0 manifest d4e3dc44)

    func testPhaseZeroTemporaryLocationsAreAcceptedAndWipedOnce() async {
        let host = Host()
        host.json = withPatterns(["tmp/t3-upload-*", "Library/Caches/t3-upload-*", "tmp/t3-save-*",
                                  "tmp/t3-preview-*", "Library/Caches/t3-extra_v2.tmp-*"])
        let life = host.process()
        await expectMount(life)
        for prefix in baselinePrefixes { host.disk.entries.insert(prefix) }
        await life.teardown(reason: .signOut).value
        XCTAssertEqual(life.state, .absent)
        for prefix in baselinePrefixes + [.temporaryPrefix("Library/Caches/t3-extra_v2.tmp-")] {
            XCTAssertEqual(host.removals.filter { $0 == prefix }.count, 1, "\(prefix)")
            XCTAssertEqual(host.verifications.filter { $0 == prefix }.count, 1, "\(prefix)")
        }
        XCTAssertTrue(host.disk.entries.isEmpty)
    }

    func testRuntimeTunnelOriginsAreRecordedBeforeUseAndUnionedIntoWipe() async throws {
        let host = Host()
        let life = host.process()
        XCTAssertThrowsError(try life.recordTunnelOrigin(macA, generation: 0), "not mounted")
        await expectMount(life)
        XCTAssertEqual(try life.recordTunnelOrigin(macA, generation: 0).absoluteString, macA)
        try life.recordTunnelOrigin(macA, generation: 0)
        try life.recordTunnelOrigin(macB, generation: 0)
        XCTAssertEqual(host.disk.fence?.tunnelOrigins, [macA, macB])
        XCTAssertEqual(host.disk.fence?.firstWorkMount, firstMount, "recording keeps the original cutoff")
        for invalid in ["https://evil.example.test", "http://mac-a.atumplatform.com", "https://atumplatform.com",
                        "https://mac-a.atumplatform.com/api", "https://MAC-A.atumplatform.com",
                        "https://u:p" + "@" + "mac-a.atumplatform.com", "https://mac-a.atumplatform.com:444", ""] {
            XCTAssertThrowsError(try life.recordTunnelOrigin(invalid, generation: 0), invalid) { error in
                XCTAssertEqual(error as? WorkGraftLifecycle.OriginRecordingError, .invalidOrigin)
            }
        }
        XCTAssertThrowsError(try life.recordTunnelOrigin(macA, generation: 1)) { error in
            XCTAssertEqual(error as? WorkGraftLifecycle.OriginRecordingError, .staleGeneration)
        }
        let cookies: [Location] = [.tunnelCookies(URL(string: macA)!), .tunnelCookies(URL(string: macB)!)]
        host.disk.entries.formUnion(cookies)
        let teardown = life.teardown(reason: .accountSwitch)
        XCTAssertThrowsError(try life.recordTunnelOrigin(macA, generation: 0), "fenced while tearing down")
        await teardown.value
        for cookie in cookies {
            XCTAssertEqual(host.removals.filter { $0 == cookie }.count, 1)
            XCTAssertTrue(host.verifications.contains(cookie))
        }
        XCTAssertTrue(host.disk.entries.isEmpty)
        XCTAssertNil(host.disk.fence)
        host.resetTrace()
        await expectMount(life, access(ownerB))
        await life.teardown(reason: .signOut).value
        XCTAssertFalse(host.removals.contains(.tunnelCookies(URL(string: macB)!)), "a clean wipe forgets origins")
    }

    func testRecordedOriginSurvivesCrashIntoNextProcessWipe() async throws {
        let host = Host()
        let life = host.process()
        await expectMount(life)
        try life.recordTunnelOrigin(macA, generation: 0)
        let cookie = Location.tunnelCookies(URL(string: macA)!)
        host.disk.entries.insert(cookie)
        // Crash: a fresh process sees the fence with the recorded origin and another owner.
        let next = Host()
        next.disk = host.disk
        await expectMount(next.process(), access(ownerB))
        XCTAssertEqual(next.removals.filter { $0 == cookie }.count, 1)
        XCTAssertFalse(next.disk.entries.contains(cookie))
        XCTAssertEqual(next.disk.fence?.ownerToken, ownerB)
        XCTAssertEqual(next.disk.fence?.tunnelOrigins, [])
    }

    func testUnpersistedOriginIsRefusedButStillWipedFromMemory() async throws {
        let host = Host()
        let life = host.process()
        await expectMount(life)
        host.fail = .saveFence
        XCTAssertThrowsError(try life.recordTunnelOrigin(macA, generation: 0)) { error in
            XCTAssertEqual(error as? WorkGraftLifecycle.OriginRecordingError, .notPersisted)
        }
        host.fail = nil
        XCTAssertEqual(host.disk.fence?.tunnelOrigins, [])
        await life.teardown(reason: .signOut).value
        XCTAssertTrue(host.removals.contains(.tunnelCookies(URL(string: macA)!)))
        XCTAssertEqual(life.state, .absent)
    }

    func testDiskFullTeardownDisposesRuntimeAndKeepsOriginsForRetry() async throws {
        let host = Host()
        let life = host.process()
        await expectMount(life)
        try life.recordTunnelOrigin(macA, generation: 0)
        host.fail = .mark(.stopJS)
        await life.teardown(reason: .accountSwitch).value
        XCTAssertEqual(life.state, .locked(.cleanupPending))
        XCTAssertTrue(host.events.contains(.dispose), "in-memory runtime is released without a durable marker")
        XCTAssertTrue(host.removals.isEmpty)
        XCTAssertThrowsError(try life.recordTunnelOrigin(macB, generation: 1))
        await expectMount(life, access(ownerB), succeeds: false)
        host.fail = nil
        await life.retryCleanup(on: .foreground)
        XCTAssertTrue(host.removals.contains(.tunnelCookies(URL(string: macA)!)))
        XCTAssertEqual(life.state, .absent)
        await expectMount(life, access(ownerB))
    }

    func testLegacyFenceWithoutOriginsStillDecodes() throws {
        let data = Data(#"{"ownerToken":"\#(ownerA.uuidString)","firstWorkMount":0}"#.utf8)
        let fence = try JSONDecoder().decode(WorkGraftFence.self, from: data)
        XCTAssertEqual(fence.ownerToken, ownerA)
        XCTAssertEqual(fence.tunnelOrigins, [])
    }

    func testFileStoreMarkerIsIdentifierAndSecretFreeAndCorruptionStaysPending() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkGraftFileMarkerStore(directory: directory)
        XCTAssertFalse(try store.hasMarker())
        XCTAssertNil(try store.loadFence())
        let fence = WorkGraftFence(ownerToken: UUID(), firstWorkMount: firstMount)
        try store.saveFence(fence)
        let url = directory.appendingPathComponent("cleanup.json")
        for step: Step in [.stopJS, .disposeRuntime, .wipe, .verify, .clear] {
            try store.saveMarker(.init(pending: true, step: step))
            let data = try Data(contentsOf: url)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(Set(object.keys), ["pending", "step"])
            XCTAssertEqual(object["pending"] as? Bool, true)
            XCTAssertEqual(object["step"] as? String, step.rawValue)
            for sentinel in [fence.ownerToken.uuidString, "@alice:example.test", "synthetic-secret"] {
                XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(sentinel))
            }
        }
        try Data("{".utf8).write(to: url)
        let relaunched = WorkGraftFileMarkerStore(directory: directory)
        XCTAssertTrue(try relaunched.hasMarker())
        XCTAssertEqual(try relaunched.loadFence(), fence)
        try relaunched.saveFence(nil)
        try relaunched.clearMarker()
        XCTAssertNil(try store.loadFence())
        XCTAssertFalse(try store.hasMarker())
    }

    func testManifestAndFenceOriginCachingEliminatesRepeatedDiskIOAndWipesPolicyStore() async throws {
        let host = Host()
        let life = host.process()
        await expectMount(life)
        XCTAssertEqual(host.events.filter { $0 == .manifest }.count, 1)
        host.resetTrace()

        // Recording a new origin writes fence once; repeating it does zero disk reads/writes.
        try life.recordTunnelOrigin(macA, generation: 0)
        XCTAssertEqual(host.events, [.saveFence])
        try life.recordTunnelOrigin(macA, generation: 0)
        try life.recordTunnelOrigin(macA, generation: 0)
        XCTAssertEqual(host.events, [.saveFence], "already-recorded origin short-circuits in memory")

        // New origin still fails closed to disk.
        try life.recordTunnelOrigin(macB, generation: 0)
        XCTAssertEqual(host.events, [.saveFence, .saveFence])

        // The next account reloads the manifest and records its own origins.
        await life.teardown(reason: .accountSwitch).value
        await expectMount(life, access(ownerB))
        XCTAssertEqual(host.events.filter { $0 == .manifest }.count, 1, "manifest reloaded after wipe")
        host.resetTrace()
        try life.recordTunnelOrigin(macA, generation: 1)
        XCTAssertEqual(host.events, [.saveFence], "cache invalidated on wipe so new account persists origin")

        // File-backed WorkGraftFileMarkerStore wipes peer-policy.json alongside owner.json.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let fileStore = WorkGraftFileMarkerStore(directory: directory, legacyDefaults: defaults)
        try fileStore.saveFence(.init(ownerToken: ownerA, firstWorkMount: firstMount))
        let key = "atum.work.peer.legacy"
        defaults.set(try JSONEncoder().encode(WorkPeerPolicyRecord(reconnectRequired: true)), forKey: key)
        XCTAssertEqual(try fileStore.loadPolicies()[key]?.reconnectRequired, true)
        XCTAssertNil(defaults.object(forKey: key))
        for url in [directory, directory.appendingPathComponent("peer-policy.json")] {
            XCTAssertEqual(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("peer-policy.json").path))
        XCTAssertEqual(try WorkGraftFileMarkerStore(directory: directory, legacyDefaults: defaults).loadPolicies()[key]?.reconnectRequired, true)
        try fileStore.saveFence(nil)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("peer-policy.json").path))
        XCTAssertTrue(try fileStore.loadPolicies().isEmpty)
    }
}
