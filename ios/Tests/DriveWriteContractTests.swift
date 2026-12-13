import CryptoKit
import Foundation
import XCTest
@testable import AtumNativeAPI

final class DriveWriteContractFixtureTests: XCTestCase {
    private var driveWritePack: URL {
        get throws {
            try XCTUnwrap(Bundle.module.url(forResource: "drive-write-v1", withExtension: nil))
        }
    }

    private func fixture(_ relativePath: String) throws -> Data {
        try Data(contentsOf: driveWritePack.appendingPathComponent(relativePath))
    }

    func testVendoredDriveWritePackMatchesCanonicalPinnedSHA256() throws {
        let pack = try driveWritePack
        let pin = try String(contentsOf: pack.appendingPathComponent("PINNED-SHA256"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(pin, DriveWriteContract.digest)

        let manifest = try XCTUnwrap(
            JSONSerialization.jsonObject(
                with: Data(contentsOf: pack.appendingPathComponent("VENDORED.json"))
            ) as? [String: String]
        )
        XCTAssertEqual(manifest["contract"], DriveWriteContract.id)
        XCTAssertEqual(manifest["digest"], DriveWriteContract.digest)
        XCTAssertEqual(manifest["sha256"], DriveWriteContract.digest)

        let computed = try Self.canonicalPackSHA256(at: pack)
        XCTAssertEqual(computed, pin, "Canonical SHA-256 over contract.json pack_files must match PINNED-SHA256")
    }

    func testAll25DriveWriteV1FixturesMatchContractExpectations() throws {
        let pack = try driveWritePack
        let contractJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(
                with: Data(contentsOf: pack.appendingPathComponent("contract.json"))
            ) as? [String: Any]
        )
        let fixtures = try XCTUnwrap(contractJSON["fixtures"] as? [[String: Any]])
        XCTAssertEqual(fixtures.count, 25, "drive-write/v1 must declare 15 accept + 10 reject fixtures")

        var acceptCount = 0
        var rejectCount = 0

        for entry in fixtures {
            let file = try XCTUnwrap(entry["file"] as? String)
            let expect = try XCTUnwrap(entry["expect"] as? String)
            let data = try fixture(file)

            if let message = entry["message"] as? String {
                if expect == "accept" {
                    acceptCount += 1
                    try assertAccept(message: message, data: data, file: file)
                } else {
                    rejectCount += 1
                    let violation = try XCTUnwrap(entry["violation"] as? String)
                    assertReject(message: message, data: data, file: file, violation: violation)
                }
            } else if let machine = entry["machine"] as? String {
                XCTAssertEqual(machine, "operation_lifecycle")
                if expect == "accept" {
                    acceptCount += 1
                    let steps = try DriveWriteLifecycleMachine.validate(sequenceData: data)
                    XCTAssertFalse(steps.isEmpty, file)
                } else {
                    rejectCount += 1
                    XCTAssertThrowsError(
                        try DriveWriteLifecycleMachine.validate(sequenceData: data),
                        "Expected reject for sequence \(file)"
                    )
                }
            } else {
                XCTFail("Fixture \(file) specifies neither message nor machine")
            }
        }

        XCTAssertEqual(acceptCount, 15)
        XCTAssertEqual(rejectCount, 10)
    }

    func testSpecificDriveWriteV1ContractSemantics() throws {
        // Capability on vs off vs fail-closed rejects.
        let capOn = try DriveWriteCapabilityDocument.decode(fixture("fixtures/capability-on.response.json"))
        XCTAssertEqual(capOn.rollout, .on)
        XCTAssertEqual(Set(capOn.grants), Set(DriveWriteGrant.allCases))
        XCTAssertTrue(capOn.teamSpaceGrants.isEmpty)
        XCTAssertTrue(capOn.toCapability().canWrite)

        let capOff = try DriveWriteCapabilityDocument.decode(fixture("fixtures/capability-off.response.json"))
        XCTAssertEqual(capOff.rollout, .off)
        XCTAssertTrue(capOff.grants.isEmpty)
        XCTAssertEqual(capOff.toCapability(), .disabled)
        XCTAssertEqual(DriveWriteCapability.decode(try fixture("fixtures/capability-off.response.json")), .disabled)

        for rejectedCap in [
            "fixtures/capability-leaks-subject.response.json",
            "fixtures/capability-off-nonempty-grants.response.json",
            "fixtures/capability-team-space-grant.response.json",
        ] {
            let bytes = try fixture(rejectedCap)
            XCTAssertThrowsError(try DriveWriteCapabilityDocument.decode(bytes), rejectedCap)
            XCTAssertEqual(DriveWriteCapability.decode(bytes), .disabled, rejectedCap)
        }

        // Committed file receipt carries proof only (no etag), while current carries live etag & sameContentAsReceipt.
        let committedFile = try DriveWriteOperationDocument.decode(
            fixture("fixtures/operation-committed-file.response.json")
        )
        XCTAssertEqual(committedFile.state, .committed)
        if case let .file(receipt) = committedFile.receipt {
            XCTAssertEqual(receipt.size, 3_482_113)
            XCTAssertEqual(receipt.checksum, "sha1 2fd4e1c67a2d28fced849ee1bb76e7391b93eb12")
        } else {
            XCTFail("Expected file receipt")
        }
        XCTAssertEqual(committedFile.current?.sameContentAsReceipt, false)
        XCTAssertEqual(committedFile.current?.etag, #""rev-b-etag""#)

        // Committed folder receipt has createdAt and no etag.
        let committedFolder = try DriveWriteOperationDocument.decode(
            fixture("fixtures/operation-committed-folder.response.json")
        )
        XCTAssertEqual(committedFolder.state, .committed)
        if case let .folder(receipt) = committedFolder.receipt {
            XCTAssertEqual(receipt.createdAt, "2026-12-13T18:05:15Z")
        } else {
            XCTFail("Expected folder receipt")
        }
        XCTAssertNil(committedFolder.current?.sameContentAsReceipt)

        // Sealed unknown decodes cleanly and preserves sealed == true.
        let sealedUnknown = try DriveWriteOperationDocument.decode(
            fixture("fixtures/operation-sealed-unknown.response.json")
        )
        XCTAssertEqual(sealedUnknown.state, .unknown)
        XCTAssertEqual(sealedUnknown.phase, .unknown)
        XCTAssertTrue(sealedUnknown.sealed)
        XCTAssertEqual(sealedUnknown.reason, "deadline_elapsed")

        // Rejected operation responses: receipt etag, relocated, offset > length.
        XCTAssertThrowsError(
            try DriveWriteOperationDocument.decode(fixture("fixtures/operation-receipt-etag-rejected.response.json"))
        )
        XCTAssertThrowsError(
            try DriveWriteOperationDocument.decode(fixture("fixtures/operation-relocated-rejected.response.json"))
        )
        XCTAssertThrowsError(
            try DriveWriteOperationDocument.decode(fixture("fixtures/operation-offset-exceeds-length.response.json"))
        )

        // Templates manifest matches frozen constants and actual SHA-1 digests.
        let templates = try DriveWriteTemplateManifest.decode(fixture("fixtures/templates-manifest.json"))
        XCTAssertEqual(templates.document.version, "md-empty/1")
        XCTAssertEqual(templates.document.byteLength, 1)
        XCTAssertEqual(templates.spreadsheet.version, "csv-empty/1")
        XCTAssertEqual(templates.spreadsheet.byteLength, 2)

        // Refusals decode strictly.
        let withdrawn = try DriveWriteRefusalDocument.decode(fixture("fixtures/refusal-rollout-withdrawn.response.json"))
        XCTAssertEqual(withdrawn.error, "drive_write_403")
        XCTAssertEqual(withdrawn.reason, .rolloutWithdrawn)

        let tooMany = try DriveWriteRefusalDocument.decode(fixture("fixtures/refusal-too-many-uploads.response.json"))
        XCTAssertEqual(tooMany.error, "drive_write_429")
        XCTAssertEqual(tooMany.reason, .tooManyUploads)

        // Lifecycle sequences: upload-commit & sealed->committed allowed; sealed->failed forbidden.
        let sealedUpgrade = try DriveWriteLifecycleMachine.validate(
            sequenceData: fixture("fixtures/operation-lifecycle-sealed-upgrade.sequence.json")
        )
        XCTAssertEqual(sealedUpgrade.last?.from, .unknownSealed)
        XCTAssertEqual(sealedUpgrade.last?.to, .committed)
        XCTAssertFalse(DriveWriteLifecycleMachine.canTransition(from: .unknownSealed, to: .failed))
        XCTAssertTrue(DriveWriteLifecycleMachine.canTransition(from: .unknownSealed, to: .committed, event: "late_positive_proof"))
    }

    private func assertAccept(message: String, data: Data, file: String) throws {
        switch message {
        case "drive_write.capability.response":
            _ = try DriveWriteCapabilityDocument.decode(data)
        case "drive_write.upload.request", "drive_write.non_upload.request":
            let request = try DriveWriteOperationRequest.decode(data)
            // Round-trip encode must also decode cleanly.
            let encoded = try request.encode()
            XCTAssertEqual(try DriveWriteOperationRequest.decode(encoded), request, file)
        case "drive_write.operation.response":
            _ = try DriveWriteOperationDocument.decode(data)
        case "drive_write.refusal.response":
            _ = try DriveWriteRefusalDocument.decode(data)
        case "drive_write.template_manifest":
            _ = try DriveWriteTemplateManifest.decode(data)
        default:
            XCTFail("Unhandled message \(message) for \(file)")
        }
    }

    private func assertReject(message: String, data: Data, file: String, violation: String) {
        switch message {
        case "drive_write.capability.response":
            XCTAssertThrowsError(try DriveWriteCapabilityDocument.decode(data), "\(file) (\(violation))")
            XCTAssertEqual(DriveWriteCapability.decode(data), .disabled, "\(file) must fail closed")
        case "drive_write.upload.request", "drive_write.non_upload.request":
            XCTAssertThrowsError(try DriveWriteOperationRequest.decode(data), "\(file) (\(violation))")
        case "drive_write.operation.response":
            XCTAssertThrowsError(try DriveWriteOperationDocument.decode(data), "\(file) (\(violation))")
        case "drive_write.refusal.response":
            XCTAssertThrowsError(try DriveWriteRefusalDocument.decode(data), "\(file) (\(violation))")
        case "drive_write.template_manifest":
            XCTAssertThrowsError(try DriveWriteTemplateManifest.decode(data), "\(file) (\(violation))")
        default:
            XCTFail("Unhandled message \(message) for \(file)")
        }
    }

    static func canonicalPackSHA256(at packRoot: URL) throws -> String {
        let contractData = try Data(contentsOf: packRoot.appendingPathComponent("contract.json"))
        let contract = try XCTUnwrap(JSONSerialization.jsonObject(with: contractData) as? [String: Any])
        let packFiles = try XCTUnwrap(contract["pack_files"] as? [String])
        var hasher = SHA256()
        for file in packFiles {
            let encodedPath = Data(file.utf8)
            let body = try Data(contentsOf: packRoot.appendingPathComponent(file))
            var pathLength = UInt32(encodedPath.count).bigEndian
            var bodyLength = UInt64(body.count).bigEndian
            hasher.update(data: Data(bytes: &pathLength, count: 4))
            hasher.update(data: encodedPath)
            hasher.update(data: Data(bytes: &bodyLength, count: 8))
            hasher.update(data: body)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

final class MobileDriveV2ContractTests: XCTestCase {
    private var mobileDriveV2Pack: URL {
        get throws {
            try XCTUnwrap(Bundle.module.url(forResource: "mobile-drive-v2", withExtension: nil))
        }
    }

    private func fixture(_ relativePath: String) throws -> Data {
        try Data(contentsOf: mobileDriveV2Pack.appendingPathComponent(relativePath))
    }

    func testVendoredMobileDriveV2PackMatchesCanonicalPinnedSHA256() throws {
        let pack = try mobileDriveV2Pack
        let pin = try String(contentsOf: pack.appendingPathComponent("PINNED-SHA256"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(pin, MobileDriveV2Contract.digest)

        let manifest = try XCTUnwrap(
            JSONSerialization.jsonObject(
                with: Data(contentsOf: pack.appendingPathComponent("VENDORED.json"))
            ) as? [String: String]
        )
        XCTAssertEqual(manifest["contract"], MobileDriveV2Contract.id)
        XCTAssertEqual(manifest["digest"], MobileDriveV2Contract.digest)
        XCTAssertEqual(manifest["sha256"], MobileDriveV2Contract.digest)

        let computed = try DriveWriteContractFixtureTests.canonicalPackSHA256(at: pack)
        XCTAssertEqual(computed, pin, "Canonical SHA-256 over mobile-drive/v2 pack_files must match PINNED-SHA256")
    }

    func testAll7MobileDriveV2FixturesMatchContractExpectations() throws {
        let pack = try mobileDriveV2Pack
        let contractJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(
                with: Data(contentsOf: pack.appendingPathComponent("contract.json"))
            ) as? [String: Any]
        )
        let fixtures = try XCTUnwrap(contractJSON["fixtures"] as? [[String: Any]])
        XCTAssertEqual(fixtures.count, 7, "mobile-drive/v2 must declare 4 accept + 3 reject fixtures")

        var acceptCount = 0
        var rejectCount = 0

        for entry in fixtures {
            let file = try XCTUnwrap(entry["file"] as? String)
            let message = try XCTUnwrap(entry["message"] as? String)
            let expect = try XCTUnwrap(entry["expect"] as? String)
            let data = try fixture(file)

            if expect == "accept" {
                acceptCount += 1
                switch message {
                case "mobile_drive_v2.capability_profile":
                    _ = try MobileDriveV2CapabilityProfile.decode(data)
                case "mobile_drive_v2.activation_gate":
                    _ = try MobileDriveV2ActivationGate.decode(data)
                default:
                    XCTFail("Unknown message \(message)")
                }
            } else {
                rejectCount += 1
                switch message {
                case "mobile_drive_v2.capability_profile":
                    XCTAssertThrowsError(try MobileDriveV2CapabilityProfile.decode(data), file)
                case "mobile_drive_v2.activation_gate":
                    XCTAssertThrowsError(try MobileDriveV2ActivationGate.decode(data), file)
                default:
                    XCTFail("Unknown message \(message)")
                }
            }
        }

        XCTAssertEqual(acceptCount, 4)
        XCTAssertEqual(rejectCount, 3)
    }

    func testFourPartActivationGateEvaluatorMatchesFixturesAndKeepsTeamSpaceReadOnly() throws {
        let driveWritePack = try XCTUnwrap(Bundle.module.url(forResource: "drive-write-v1", withExtension: nil))
        let capOn = try DriveWriteCapabilityDocument.decode(
            Data(contentsOf: driveWritePack.appendingPathComponent("fixtures/capability-on.response.json"))
        )
        let capOff = try DriveWriteCapabilityDocument.decode(
            Data(contentsOf: driveWritePack.appendingPathComponent("fixtures/capability-off.response.json"))
        )

        let expectedActive = try MobileDriveV2ActivationGate.decode(fixture("fixtures/gate-active-personal.json"))
        let evaluatedActive = MobileDriveV2ActivationGate.evaluate(
            capability: capOn,
            clientCompiled: true,
            spaceKind: .personal
        )
        XCTAssertEqual(evaluatedActive, expectedActive)
        XCTAssertTrue(evaluatedActive.plusEnabled)

        let expectedOff = try MobileDriveV2ActivationGate.decode(fixture("fixtures/gate-inactive-rollout-off.json"))
        let evaluatedOff = MobileDriveV2ActivationGate.evaluate(
            capability: capOff,
            clientCompiled: true,
            spaceKind: .personal
        )
        XCTAssertEqual(evaluatedOff, expectedOff)
        XCTAssertFalse(evaluatedOff.plusEnabled)

        // Team Space is strictly read-only even when capability is on and client is compiled.
        let evaluatedTeam = MobileDriveV2ActivationGate.evaluate(
            capability: capOn,
            clientCompiled: true,
            spaceKind: .team
        )
        XCTAssertFalse(evaluatedTeam.plusEnabled)
        XCTAssertTrue(evaluatedTeam.activeGrants.isEmpty)
        XCTAssertFalse(evaluatedTeam.spaceEligible)

        // Missing/undecodable capability evaluates to off.
        let evaluatedMissing = MobileDriveV2ActivationGate.evaluate(
            capability: nil,
            clientCompiled: true,
            spaceKind: .personal
        )
        XCTAssertFalse(evaluatedMissing.plusEnabled)
        XCTAssertTrue(evaluatedMissing.activeGrants.isEmpty)
    }
}
