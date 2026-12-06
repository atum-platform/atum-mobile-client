import Foundation
import XCTest
@testable import AtumNativeAPI

final class WorkPlanMachinesTests: XCTestCase {
    private let airID = try! NativeID("33333333-3333-4333-8333-3333333333c1")
    private let miniID = try! NativeID("44444444-4444-4444-8444-4444444444c2")
    private let studioID = try! NativeID("55555555-5555-4555-8555-5555555555c3")
    private let proID = try! NativeID("66666666-6666-4666-8666-6666666666c4")

    func testHonorsServerOwned0606HeartbeatLivenessStatesDirectly() throws {
        // Now = t = 100_000 s. `observedAt` is intentionally 3 hours stale (outside legacy 90 m window)
        // for online/degraded, and intentionally fresh (10 s ago) for sleeping/offline,
        // proving server-owned `liveness` wins over legacy `observedAt` calculation.
        let now = Date(timeIntervalSince1970: 100_000)
        let staleObservedMs: Int64 = (100_000 - 10_800) * 1_000
        let freshObservedMs: Int64 = (100_000 - 10) * 1_000
        let recentHeartbeatMs: Int64 = (100_000 - 25) * 1_000
        let degradedHeartbeatMs: Int64 = (100_000 - 150) * 1_000

        let body = """
        {
          "consent": { "provider": "codex", "state": "on", "devices": [] },
          "facts": [
            {
              "deviceServiceId": "\(airID.rawValue)",
              "provider": "codex",
              "status": "connected",
              "observedAt": \(staleObservedMs),
              "displayName": "MacBook Air",
              "liveness": "online",
              "livenessSource": "heartbeat",
              "lastHeartbeatAt": \(recentHeartbeatMs),
              "avgRttMs": 42,
              "models": [{ "id": "gpt-6.1" }]
            },
            {
              "deviceServiceId": "\(miniID.rawValue)",
              "provider": "codex",
              "status": "connected",
              "observedAt": \(staleObservedMs),
              "displayName": "Mac mini",
              "liveness": "degraded",
              "livenessSource": "heartbeat",
              "lastHeartbeatAt": \(degradedHeartbeatMs),
              "avgRttMs": 320
            },
            {
              "deviceServiceId": "\(studioID.rawValue)",
              "provider": "codex",
              "status": "connected",
              "observedAt": \(freshObservedMs),
              "displayName": "Mac Studio",
              "liveness": "sleeping",
              "livenessSource": "heartbeat",
              "lastHeartbeatAt": \(recentHeartbeatMs)
            },
            {
              "deviceServiceId": "\(proID.rawValue)",
              "provider": "codex",
              "status": "connected",
              "observedAt": \(freshObservedMs),
              "displayName": "Mac Pro",
              "liveness": "offline",
              "livenessSource": "legacy_fact"
            }
          ]
        }
        """

        let snapshot = try JSONDecoder().decode(WorkPlanMachinesSnapshot.self, from: Data(body.utf8))
        let machines = try snapshot.machines(for: .codex, now: now)
        XCTAssertEqual(machines.count, 4)

        let byID = Dictionary(uniqueKeysWithValues: machines.map { ($0.id, $0) })
        let air = try XCTUnwrap(byID[airID])
        XCTAssertTrue(air.online)
        XCTAssertEqual(air.liveness, .online)
        XCTAssertEqual(air.livenessSource, .heartbeat)
        XCTAssertEqual(air.lastHeartbeatAt, recentHeartbeatMs)
        XCTAssertEqual(air.avgRttMs, 42)
        XCTAssertEqual(air.models, ["gpt-6.1"])

        let mini = try XCTUnwrap(byID[miniID])
        XCTAssertTrue(mini.online, "degraded Macs remain reachable until offline/sleeping")
        XCTAssertEqual(mini.liveness, .degraded)
        XCTAssertEqual(mini.livenessSource, .heartbeat)
        XCTAssertEqual(mini.avgRttMs, 320)

        let studio = try XCTUnwrap(byID[studioID])
        XCTAssertFalse(studio.online, "sleeping Macs must not appear online even with fresh observedAt")
        XCTAssertEqual(studio.liveness, .sleeping)

        let pro = try XCTUnwrap(byID[proID])
        XCTAssertFalse(pro.online, "server-reported offline must win even with fresh observedAt")
        XCTAssertEqual(pro.liveness, .offline)
        XCTAssertEqual(pro.livenessSource, .legacyFact)
        XCTAssertNil(pro.lastHeartbeatAt)
        XCTAssertNil(pro.avgRttMs)
    }

    func testLegacyFactFallbackUses90MinuteWindowWhenHeartbeatFieldsAbsent() throws {
        let now = Date(timeIntervalSince1970: 100_000)
        let boundaryMs: Int64 = (100_000 - Int64(WorkHeartbeatThresholds.legacyFactOnlineWindowSeconds)) * 1_000
        let body = """
        {
          "consent": { "provider": "claude", "state": "on", "devices": [] },
          "facts": [
            {
              "deviceServiceId": "\(airID.rawValue)",
              "provider": "claude",
              "status": "connected",
              "observedAt": \(boundaryMs),
              "displayName": "MacBook Air"
            }
          ]
        }
        """

        let snapshot = try JSONDecoder().decode(WorkPlanMachinesSnapshot.self, from: Data(body.utf8))
        let atBoundary = try snapshot.machines(for: .claude, now: now)
        XCTAssertEqual(atBoundary, [
            WorkPlanMachine(id: airID, plan: .claude, name: "MacBook Air", online: true, models: nil),
        ])
        XCTAssertNil(atBoundary.first?.liveness)

        let pastBoundary = try snapshot.machines(for: .claude, now: now.addingTimeInterval(1))
        XCTAssertEqual(pastBoundary.first?.online, false)
    }

    func testRejectsMalformed0606LivenessInvariants() throws {
        let now = Date(timeIntervalSince1970: 100_000)
        // heartbeat source requires lastHeartbeatAt
        let missingHeartbeat = """
        {
          "consent": { "provider": "codex", "state": "on", "devices": [] },
          "facts": [{
            "deviceServiceId": "\(airID.rawValue)",
            "provider": "codex",
            "status": "connected",
            "liveness": "online",
            "livenessSource": "heartbeat"
          }]
        }
        """
        let snap1 = try JSONDecoder().decode(WorkPlanMachinesSnapshot.self, from: Data(missingHeartbeat.utf8))
        XCTAssertThrowsError(try snap1.machines(for: .codex, now: now))

        // legacy_fact forbids lastHeartbeatAt / avgRttMs
        let legacyWithTelemetry = """
        {
          "consent": { "provider": "codex", "state": "on", "devices": [] },
          "facts": [{
            "deviceServiceId": "\(airID.rawValue)",
            "provider": "codex",
            "status": "connected",
            "liveness": "online",
            "livenessSource": "legacy_fact",
            "lastHeartbeatAt": 99990000
          }]
        }
        """
        let snap2 = try JSONDecoder().decode(WorkPlanMachinesSnapshot.self, from: Data(legacyWithTelemetry.utf8))
        XCTAssertThrowsError(try snap2.machines(for: .codex, now: now))

        // avgRttMs > 600_000 rejected
        let hugeRtt = """
        {
          "consent": { "provider": "codex", "state": "on", "devices": [] },
          "facts": [{
            "deviceServiceId": "\(airID.rawValue)",
            "provider": "codex",
            "status": "connected",
            "liveness": "online",
            "livenessSource": "heartbeat",
            "lastHeartbeatAt": 99990000,
            "avgRttMs": 600001
          }]
        }
        """
        let snap3 = try JSONDecoder().decode(WorkPlanMachinesSnapshot.self, from: Data(hugeRtt.utf8))
        XCTAssertThrowsError(try snap3.machines(for: .codex, now: now))
    }

    func testHeartbeatThresholdFallbackWithoutExplicitLivenessField() throws {
        let now = Date(timeIntervalSince1970: 100_000)
        let onlineRes = try WorkPlanMachinesSnapshot.resolveLiveness(
            status: .connected, observedAt: nil, liveness: nil, livenessSource: nil,
            lastHeartbeatAt: (100_000 - 90) * 1_000, avgRttMs: 50, now: now
        )
        XCTAssertEqual(onlineRes.online, true)
        XCTAssertEqual(onlineRes.liveness, .online)

        let degradedRes = try WorkPlanMachinesSnapshot.resolveLiveness(
            status: .connected, observedAt: nil, liveness: nil, livenessSource: nil,
            lastHeartbeatAt: (100_000 - 300) * 1_000, avgRttMs: 50, now: now
        )
        XCTAssertEqual(degradedRes.online, true)
        XCTAssertEqual(degradedRes.liveness, .degraded)

        let offlineRes = try WorkPlanMachinesSnapshot.resolveLiveness(
            status: .connected, observedAt: nil, liveness: nil, livenessSource: nil,
            lastHeartbeatAt: (100_000 - 301) * 1_000, avgRttMs: 50, now: now
        )
        XCTAssertEqual(offlineRes.online, false)
        XCTAssertEqual(offlineRes.liveness, .offline)
    }
}
