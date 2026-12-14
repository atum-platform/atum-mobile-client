import CryptoKit
import Foundation
import XCTest
@testable import AtumNativeAPI

final class CompanyWorkContractTests: XCTestCase {
    // MARK: - Fixture Pack Helpers

    private var packRoot: URL {
        if let bundled = Bundle.module.url(forResource: "company-work-v1", withExtension: nil) {
            return bundled
        }
        // Resolves ios/Tests/Fixtures/company-work-v1 relative to ios/Tests/AtumNativeAPI/CompanyWorkContractTests.swift
        return URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/company-work-v1", isDirectory: true)
    }

    private func fixtureData(_ relativePath: String) throws -> Data {
        try Data(contentsOf: packRoot.appendingPathComponent(relativePath))
    }

    private func fixtureJSON(_ relativePath: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: try fixtureData(relativePath)) as? [String: Any])
    }

    // MARK: - Pinned Pack Integrity

    func testVendoredPackMatchesFrozenPinAndContractMetadata() throws {
        let pin = try String(contentsOf: packRoot.appendingPathComponent("PINNED-SHA256"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(pin, CompanyWorkContract.pinnedSHA256)

        let contract = try fixtureJSON("contract.json")
        XCTAssertEqual(contract["contract_id"] as? String, "atum.company-work")
        XCTAssertEqual(contract["version"] as? Int, 1)
        XCTAssertEqual(contract["status"] as? String, "frozen")

        let packFiles = try XCTUnwrap(contract["pack_files"] as? [String])
        XCTAssertEqual(packFiles.count, 171)

        // Verify schemas.json is valid JSON matching the frozen contract pack.
        let schemas = try fixtureJSON("schemas.json")
        XCTAssertNotNil(schemas["CompanyWorkCapabilitiesResponseSchema"])
        XCTAssertNotNil(schemas["CompanyWorkSummaryResponseSchema"])

        // Public mobile subset excludes device operations and compact-token fixtures.
        // Pin the included bytes too, so a missing file cannot disable verification.
        let vendored = packFiles.filter { FileManager.default.fileExists(atPath: packRoot.appendingPathComponent($0).path) }
        XCTAssertEqual(vendored.count, 126)
        XCTAssertEqual(try Self.lengthPrefixedPackSHA256(packRoot: packRoot, packFiles: vendored),
                       "5d442869464c9599f513376a62f35b96233f6ee9909c88c8af2937514f59dfab")
    }

    private static func lengthPrefixedPackSHA256(packRoot: URL, packFiles: [String]) throws -> String {
        var hasher = SHA256()
        for rel in packFiles {
            let nameBytes = Data(rel.utf8)
            var nameLen = UInt32(nameBytes.count).bigEndian
            hasher.update(data: Data(bytes: &nameLen, count: 4))
            hasher.update(data: nameBytes)

            let body = try Data(contentsOf: packRoot.appendingPathComponent(rel))
            var bodyLen = UInt64(body.count).bigEndian
            hasher.update(data: Data(bytes: &bodyLen, count: 8))
            hasher.update(data: body)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Platform Fixtures (Accept & Reject)

    func testPlatformCapabilityFixturesAcceptAndReject() throws {
        let enabled = try CompanyWorkCapabilitiesResponse.decode(
            fixtureData("fixtures/platform/capabilities-enabled.response.accept.json")
        )
        let companyID = try NativeID("c1111111-1111-4111-8111-111111111111")
        XCTAssertTrue(enabled.isEnabled(for: companyID))
        XCTAssertEqual(enabled.companies[companyID]?.allowOnce, false)

        let flagOff = try CompanyWorkCapabilitiesResponse.decode(
            fixtureData("fixtures/platform/capabilities-flag-off.response.accept.json")
        )
        XCTAssertTrue(flagOff.companies.isEmpty)
        XCTAssertFalse(flagOff.isEnabled(for: companyID))

        // Gate G-ACP HOLD: allowOnce == true MUST reject strictly and fail-closed to empty.
        let badBytes = try fixtureData("fixtures/platform/capabilities-allow-once-true.response.reject.json")
        XCTAssertThrowsError(try CompanyWorkCapabilitiesResponse.decode(badBytes))
        XCTAssertEqual(CompanyWorkCapabilitiesResponse.decodeFailClosed(badBytes), .empty)
        XCTAssertFalse(CompanyWorkCapabilitiesResponse.decodeFailClosed(badBytes).isEnabled(for: companyID))
    }

    func testPlatformWorkSummaryFixturesAcceptAndReject() throws {
        let owner = try CompanyWorkSummaryResponse.decode(
            fixtureData("fixtures/platform/work-summary-owner.response.accept.json")
        )
        XCTAssertEqual(owner.callerRole, .owner)
        XCTAssertEqual(owner.callerAuthority, .approve)
        XCTAssertEqual(owner.projectAccess, .onProject)
        XCTAssertEqual(owner.spend?.state, .on)
        XCTAssertEqual(owner.host?.cardState, .ready)
        XCTAssertEqual(owner.host?.projectName, "Settlement")

        let memberNone = try CompanyWorkSummaryResponse.decode(
            fixtureData("fixtures/platform/work-summary-member-none-for-you.response.accept.json")
        )
        XCTAssertEqual(memberNone.callerRole, .member)
        XCTAssertNil(memberNone.callerAuthority)
        XCTAssertEqual(memberNone.projectAccess, .noneForYou)
        XCTAssertNil(memberNone.spend)
        XCTAssertNil(memberNone.host)

        // Rejects: member cannot see spend; off-project caller cannot see host card.
        XCTAssertThrowsError(try CompanyWorkSummaryResponse.decode(
            fixtureData("fixtures/platform/work-summary-member-spend.response.reject.json")
        ))
        XCTAssertThrowsError(try CompanyWorkSummaryResponse.decode(
            fixtureData("fixtures/platform/work-summary-off-project-host.response.reject.json")
        ))
    }

    func testPlatformRequestAndResponseFixturesAcceptAndReject() throws {
        let mintReq = try CompanyWorkMintRequest.decode(
            fixtureData("fixtures/platform/assertion.request.accept.json")
        )
        XCTAssertEqual(mintReq.body.company.rawValue, "c1111111-1111-4111-8111-111111111111")
        let vectors = try fixtureJSON("fixtures/vectors/canonical-actions.vectors.json")
        let keys = try XCTUnwrap(vectors["publicKeys"] as? [String: [String: Any]])
        let spki = try XCTUnwrap(keys["desktopIdentity"]?["spkiB64u"] as? String)
        XCTAssertTrue(try CompanyWorkP256Verifier.verify(
            signatureBase64URL: mintReq.sig,
            preimage: CompanyWorkCanonicalAction.mintRequestPreimage(mintReq.body).bytes,
            spkiDERBase64URL: spki
        ))

        let replyReq = try CompanyWorkTicketIssueRequest.decode(
            fixtureData("fixtures/platform/ticket-reply.request.accept.json")
        )
        XCTAssertEqual(replyReq.kind, .reply)

        let denyReq = try CompanyWorkTicketIssueRequest.decode(
            fixtureData("fixtures/platform/ticket-deny.request.accept.json")
        )
        XCTAssertEqual(denyReq.kind, .deny)

        let stopReq = try CompanyWorkTicketIssueRequest.decode(
            fixtureData("fixtures/platform/ticket-stop.request.accept.json")
        )
        XCTAssertEqual(stopReq.kind, .stop)

        // Reject reserved kinds & invalid ticket lifetime.
        XCTAssertThrowsError(try CompanyWorkTicketIssueRequest.decode(
            fixtureData("fixtures/platform/ticket-allow-once-reserved.request.reject.json")
        ))
        XCTAssertThrowsError(try CompanyWorkTicketIssueRequest.decode(
            fixtureData("fixtures/platform/ticket-answer-reserved.request.reject.json")
        ))
        XCTAssertThrowsError(try CompanyWorkTicketIssueRequest.decode(
            fixtureData("fixtures/platform/ticket-bad-lifetime.request.reject.json")
        ))

        let actions = try CompanyWorkActionsListResponse.decode(
            fixtureData("fixtures/platform/actions.response.accept.json")
        )
        XCTAssertFalse(actions.actions.isEmpty)
        XCTAssertThrowsError(try CompanyWorkActionsListResponse.decode(
            fixtureData("fixtures/platform/actions-erased-ref.response.reject.json")
        ))

        let jwks = try CompanyWorkJWKSResponse.decode(
            fixtureData("fixtures/platform/jwks.response.accept.json")
        )
        XCTAssertFalse(jwks.keys.isEmpty)
    }

    func testAllPlatformErrorFixturesAndRefusalCodesVector() throws {
        let vec = try fixtureJSON("fixtures/vectors/refusal-codes.vectors.json")
        let platformRows = try XCTUnwrap(vec["platformAndGateway"] as? [[String: Any]])
        XCTAssertEqual(platformRows.count, 28)
        XCTAssertEqual(CompanyWorkPlatformRefusalCode.allCases.count, 28)

        for row in platformRows {
            let codeRaw = try XCTUnwrap(row["code"] as? String)
            let status = try XCTUnwrap(row["status"] as? Int)
            let code = try XCTUnwrap(CompanyWorkPlatformRefusalCode(rawValue: codeRaw), codeRaw)
            XCTAssertEqual(code.expectedHTTPStatus, status, codeRaw)

            let kebab = codeRaw.replacingOccurrences(of: "_", with: "-")
            let data = try fixtureData("fixtures/platform/error-\(kebab).response.accept.json")
            let decoded = try CompanyWorkPlatformErrorResponse.decode(data)
            XCTAssertEqual(decoded.error, code, codeRaw)
            if code == .freshAcceptanceRequired {
                XCTAssertNotNil(decoded.details)
            } else {
                XCTAssertNil(decoded.details)
            }
        }

        XCTAssertThrowsError(try CompanyWorkPlatformErrorResponse.decode(
            fixtureData("fixtures/platform/error-fresh-acceptance-missing-details.response.reject.json")
        ))

        let doorRows = try XCTUnwrap(vec["door"] as? [[String: Any]])
        XCTAssertEqual(doorRows.count, 15)
        XCTAssertEqual(CompanyWorkDoorRefusalCode.allCases.count, 15)

        for row in doorRows {
            let codeRaw = try XCTUnwrap(row["code"] as? String)
            let status = try XCTUnwrap(row["status"] as? Int)
            let code = try XCTUnwrap(CompanyWorkDoorRefusalCode(rawValue: codeRaw), codeRaw)
            XCTAssertEqual(code.expectedHTTPStatus, status, codeRaw)

            let kebab = codeRaw.replacingOccurrences(of: "_", with: "-")
            let data = try fixtureData("fixtures/door/error-\(kebab).response.accept.json")
            let decoded = try CompanyWorkDoorErrorResponse.decode(data)
            XCTAssertEqual(decoded.error, code, codeRaw)
        }

        // Extra already_resolved resolver variants
        let hostLocal = try CompanyWorkDoorErrorResponse.decode(
            fixtureData("fixtures/door/error-already-resolved-host-local.response.accept.json")
        )
        XCTAssertEqual(hostLocal.alreadyResolved?.resolver, .hostLocal)

        let unknown = try CompanyWorkDoorErrorResponse.decode(
            fixtureData("fixtures/door/error-already-resolved-unknown.response.accept.json")
        )
        XCTAssertEqual(unknown.alreadyResolved?.resolver, .unknown)
    }

    // MARK: - Assertion & Boundary Fixtures

    func testAllAssertionAndBoundaryFixturesAcceptAndReject() throws {
        // Header
        let header = try CompanyWorkJWTHeader.decode(fixtureData("fixtures/assertion/header.accept.json"))
        XCTAssertEqual(header.typ, CompanyWorkContract.assertionTyp)
        XCTAssertThrowsError(try CompanyWorkJWTHeader.decode(fixtureData("fixtures/assertion/header-wrong-typ.reject.json")))

        // Read claims
        let readClaims = try CompanyWorkReadAssertionClaims.decode(fixtureData("fixtures/assertion/read-claims.accept.json"))
        XCTAssertEqual(readClaims.space, "company")
        XCTAssertEqual(readClaims.purpose, "read")
        for reject in [
            "fixtures/assertion/read-claims-aud-mismatch.reject.json",
            "fixtures/assertion/read-claims-leaked-principal.reject.json",
            "fixtures/assertion/read-claims-overlong-61s.reject.json",
            "fixtures/assertion/read-claims-personal-space.reject.json",
        ] {
            XCTAssertThrowsError(try CompanyWorkReadAssertionClaims.decode(fixtureData(reject)), reject)
        }

        // Ticket claims
        for accept in [
            "fixtures/assertion/ticket-reply-claims.accept.json",
            "fixtures/assertion/ticket-deny-claims.accept.json",
            "fixtures/assertion/ticket-stop-claims.accept.json",
        ] {
            _ = try CompanyWorkTicketClaims.decode(fixtureData(accept))
        }
        for reject in [
            "fixtures/assertion/ticket-actor-authority-mismatch.reject.json",
            "fixtures/assertion/ticket-actor-ref-mismatch.reject.json",
            "fixtures/assertion/ticket-allow-once-reserved.reject.json",
            "fixtures/assertion/ticket-answer-reserved.reject.json",
            "fixtures/assertion/ticket-aud-mismatch.reject.json",
            "fixtures/assertion/ticket-cnf-jkt-mismatch.reject.json",
            "fixtures/assertion/ticket-lifetime-not-120s.reject.json",
            "fixtures/assertion/ticket-read-only.reject.json",
        ] {
            XCTAssertThrowsError(try CompanyWorkTicketClaims.decode(fixtureData(reject)), reject)
        }

        // RD-7 Boundary B4 fixtures
        let b4Host = try CompanyWorkRD7BoundaryRefusal.decode(
            fixtureData("fixtures/boundary/b4-rd7-refuses-company-host.accept.json")
        )
        if case let .companyHost(_, _, _, _, _, sealOnly) = b4Host {
            XCTAssertTrue(sealOnly)
        } else {
            XCTFail("Expected companyHost boundary refusal")
        }
        let b4Proj = try CompanyWorkRD7BoundaryRefusal.decode(
            fixtureData("fixtures/boundary/b4-rd7-refuses-claimed-project.accept.json")
        )
        if case .claimedProject = b4Proj {
            // ok
        } else {
            XCTFail("Expected claimedProject boundary refusal")
        }
        XCTAssertThrowsError(try CompanyWorkRD7BoundaryRefusal.decode(
            fixtureData("fixtures/boundary/b4-company-host-admitted.reject.json")
        ))
    }

    // MARK: - Door Response Fixtures

    func testDoorResponseFixturesAcceptAndReject() throws {
        let status = try CompanyWorkDoorStatusResponse.decode(fixtureData("fixtures/door/status.response.accept.json"))
        XCTAssertEqual(status.allowOnce, false)

        let query = try CompanyWorkThreadsQuery.decode(fixtureData("fixtures/door/threads.query.accept.json"))
        XCTAssertEqual(query.group, .needsYou)
        XCTAssertThrowsError(try CompanyWorkThreadsQuery.decode(
            fixtureData("fixtures/door/threads-forbidden-if-view.query.reject.json")
        ))

        let firstPage = try CompanyWorkThreadsFirstPageResponse.decode(
            fixtureData("fixtures/door/threads-first-page.response.accept.json")
        )
        XCTAssertEqual(firstPage.threads.count, 1)
        XCTAssertEqual(firstPage.counts.needsYou, 1)
        XCTAssertThrowsError(try CompanyWorkThreadsFirstPageResponse.decode(
            fixtureData("fixtures/door/threads-forbidden-unchanged.response.reject.json")
        ))

        let nextPage = try CompanyWorkThreadsNextPageResponse.decode(
            fixtureData("fixtures/door/threads-next-page.response.accept.json")
        )
        XCTAssertFalse(nextPage.view.isEmpty)

        let detail = try CompanyWorkThreadDetailResponse.decode(
            fixtureData("fixtures/door/thread-detail.response.accept.json")
        )
        XCTAssertEqual(detail.items.count, 7)
        // Reject thread detail where remote.allow == true (Gate G-ACP HOLD)
        XCTAssertThrowsError(try CompanyWorkThreadDetailResponse.decode(
            fixtureData("fixtures/door/thread-detail-allow-enabled.response.reject.json")
        ))

        let replyStarted = try CompanyWorkDoorReplyResponse.decode(
            fixtureData("fixtures/door/reply-started.response.accept.json")
        )
        if case .recorded(.started, _, _, _) = replyStarted {} else { XCTFail("Expected started") }

        let replyQueued = try CompanyWorkDoorReplyResponse.decode(
            fixtureData("fixtures/door/reply-queued.response.accept.json")
        )
        if case .recorded(.queued, _, _, _) = replyQueued {} else { XCTFail("Expected queued") }

        let replyPruned = try CompanyWorkDoorReplyResponse.decode(
            fixtureData("fixtures/door/reply-pruned-unknown.response.accept.json")
        )
        XCTAssertEqual(replyPruned, .prunedUnknown)

        let denyResp = try CompanyWorkDoorDenyResponse.decode(
            fixtureData("fixtures/door/deny.response.accept.json")
        )
        if case .recorded(_, _, .pending) = denyResp {} else { XCTFail("Expected pending deny") }
    }

    // MARK: - Canonical Action Vectors & P-256 P1363 Signing

    func testCanonicalActionVectorsByteForByteAndGoldenSignatures() throws {
        let vec = try fixtureJSON("fixtures/vectors/canonical-actions.vectors.json")
        let publicKeys = try XCTUnwrap(vec["publicKeys"] as? [String: [String: Any]])
        let cases = try XCTUnwrap(vec["cases"] as? [[String: Any]])
        XCTAssertEqual(cases.count, 7)

        for (name, keyObj) in publicKeys {
            let spkiB64 = try XCTUnwrap(keyObj["spkiB64u"] as? String)
            let expectedKid = try XCTUnwrap(keyObj["kid"] as? String)
            let spki = try PhoneEnrollment.decodeBase64URL(spkiB64)
            XCTAssertEqual(PhoneEnrollment.keyID(spki: spki), expectedKid, "kid mismatch for \(name)")
        }

        for entry in cases {
            let id = try XCTUnwrap(entry["id"] as? String)
            let kindRaw = try XCTUnwrap(entry["kind"] as? String)
            let kind = try XCTUnwrap(CompanyWorkActionKind(rawValue: kindRaw), id)
            let payload = try XCTUnwrap(entry["payload"] as? [String: Any])
            let expectedUTF8 = try XCTUnwrap(entry["canonicalBytesUtf8"] as? String)
            let expectedSHA = try XCTUnwrap(entry["canonicalBytesSha256"] as? String)
            let keyName = try XCTUnwrap(entry["keyName"] as? String)

            if kind == .reply, let text = entry["text"] as? String {
                XCTAssertEqual(try CompanyWorkCanonicalAction.replyTextDigest(text), payload["textSha256"] as? String, id)
            }

            let envelope = try CompanyWorkCanonicalAction.vectorPreimage(kind: kind, payloadJSON: payload)
            XCTAssertEqual(envelope.utf8, expectedUTF8, "Canonical UTF-8 mismatch for \(id)")
            XCTAssertEqual(envelope.sha256Hex, expectedSHA, "Canonical SHA-256 mismatch for \(id)")

            // Also verify typed Reply & Deny preimage builders match byte-for-byte.
            let payloadData = try JSONSerialization.data(withJSONObject: payload)
            if kind == .reply {
                let typed = try NativeAPI.decode(CompanyWorkReplyAction.self, from: payloadData)
                let typedEnv = try CompanyWorkCanonicalAction.replyPreimage(typed)
                XCTAssertEqual(typedEnv, envelope, "Typed Reply mismatch for \(id)")
            } else if kind == .deny {
                let typed = try NativeAPI.decode(CompanyWorkDenyAction.self, from: payloadData)
                let typedEnv = try CompanyWorkCanonicalAction.denyPreimage(typed)
                XCTAssertEqual(typedEnv, envelope, "Typed Deny mismatch for \(id)")
            }

            // Verify golden P-256 P1363 signature from vector.
            let sig = try XCTUnwrap(entry["sig"] as? String, "Missing golden sig for \(id)")
            let keyObj = try XCTUnwrap(publicKeys[keyName])
            let spkiB64 = try XCTUnwrap(keyObj["spkiB64u"] as? String)
            let valid = try CompanyWorkP256Verifier.verify(
                signatureBase64URL: sig,
                preimage: envelope.bytes,
                spkiDERBase64URL: spkiB64
            )
            XCTAssertTrue(valid, "Golden P-256 signature failed for \(id)")

            // Verify tampered payload produces a different digest and fails signature.
            if let tampered = entry["tamperedPayload"] as? [String: Any] {
                let tamperedEnv = try CompanyWorkCanonicalAction.vectorPreimage(kind: kind, payloadJSON: tampered)
                XCTAssertNotEqual(tamperedEnv.sha256Hex, expectedSHA, "Tampered digest must diverge for \(id)")
                XCTAssertFalse(try CompanyWorkP256Verifier.verify(
                    signatureBase64URL: sig,
                    preimage: tamperedEnv.bytes,
                    spkiDERBase64URL: spkiB64
                ), "Tampered payload must fail signature verification for \(id)")
            }
        }
    }

    func testCanonicalJSONRejectsNonASCIIAndRoundTripsPhoneApprovalSigner() async throws {
        // Reject non-ASCII in canonical action strings.
        XCTAssertThrowsError(
            try CompanyWorkCanonicalJSON.serialize(.object(["thread": .string("thr_café")]), requireASCII: true)
        )

        // Round-trip P-256 P1363 sign & verify via PhoneApprovalCompanyWorkSigner adapter.
        let softwareKeys = SoftwareP256KeyStore()
        try softwareKeys.create(.identity)
        let deviceID = try NativeID("c6666666-6666-4666-8666-666666666661")
        let signer = try PhoneApprovalCompanyWorkSigner(deviceID: deviceID, enrollmentEpoch: 4, keyStore: softwareKeys)

        let identity = try await signer.clientIdentity()
        XCTAssertEqual(identity.deviceID, deviceID)
        XCTAssertEqual(identity.enrollmentEpoch, 4)

        let mintBody = try CompanyWorkMintBody(
            company: NativeID("c1111111-1111-4111-8111-111111111111"),
            designation: NativeID("c3333333-3333-4333-8333-333333333333"),
            client: CompanyWorkMintClientRef(id: identity.deviceID, epoch: identity.enrollmentEpoch),
            iat: 1_797_200_000,
            nonce: "Y3dfbm9uY2VfbWludF8wMDAx"
        )
        let preimage = try CompanyWorkCanonicalAction.mintRequestPreimage(mintBody)
        let sig = try await signer.signIdentity(preimage: preimage.bytes, reason: "test")
        XCTAssertEqual(sig.count, 86)

        let spki = try softwareKeys.publicKey(.identity)
        let verified = try CompanyWorkP256Verifier.verify(
            signatureBase64URL: sig,
            preimage: preimage.bytes,
            spkiDERBase64URL: spki.phoneBase64URL
        )
        XCTAssertTrue(verified)
    }

    // MARK: - Role & Permission Matrix Vector

    func testRolePermissionMatrixMatchesAllFrozenVectorCases() throws {
        let vec = try fixtureJSON("fixtures/vectors/role-permission-matrix.vectors.json")
        let cases = try XCTUnwrap(vec["cases"] as? [[String: Any]])
        XCTAssertFalse(cases.isEmpty)

        for row in cases {
            let callerObj = try XCTUnwrap(row["caller"] as? [String: Any])
            let callerID = try XCTUnwrap(row["callerId"] as? String)
            let actionRaw = try XCTUnwrap(row["action"] as? String)
            let expectedAllowed = try XCTUnwrap(row["allowed"] as? Bool)
            let expectedReason = row["reason"] as? String

            let profile = CompanyWorkCallerProfile(
                principalKind: try XCTUnwrap(CompanyWorkCallerProfile.PrincipalKind(rawValue: try XCTUnwrap(callerObj["principalKind"] as? String))),
                humanActive: try XCTUnwrap(callerObj["humanActive"] as? Bool),
                companyOpen: try XCTUnwrap(callerObj["companyOpen"] as? Bool),
                membershipState: try XCTUnwrap(CompanyWorkCallerProfile.MembershipState(rawValue: try XCTUnwrap(callerObj["membershipState"] as? String))),
                role: (callerObj["role"] as? String).flatMap(CompanyWorkRole.init(rawValue:)),
                onProject: try XCTUnwrap(callerObj["onProject"] as? Bool),
                designationActive: try XCTUnwrap(callerObj["designationActive"] as? Bool),
                workSwitchOn: try XCTUnwrap(callerObj["workSwitchOn"] as? Bool),
                memberAuthority: try XCTUnwrap(CompanyWorkAuthority(rawValue: try XCTUnwrap(callerObj["memberAuthority"] as? String)))
            )
            let action = try XCTUnwrap(CompanyWorkMatrixAction(rawValue: actionRaw), actionRaw)
            let verdict = CompanyWorkPermissionMatrix.evaluate(caller: profile, action: action)

            switch verdict {
            case .allowed:
                XCTAssertTrue(expectedAllowed, "Expected denial for \(callerID) / \(actionRaw)")
            case let .denied(reason):
                XCTAssertFalse(expectedAllowed, "Expected allow for \(callerID) / \(actionRaw)")
                XCTAssertEqual(reason.rawValue, expectedReason, "Reason mismatch for \(callerID) / \(actionRaw)")
            }
        }
    }

    // MARK: - Client Transport, Header Separation, & Zero-Skew Expiry

    func testClientCapabilityHeadersAndRefusalOfReservedActions() async throws {
        let transport = RecordingHTTPTransport()
        let enabledBytes = try fixtureData("fixtures/platform/capabilities-enabled.response.accept.json")
        await transport.enqueue(status: 200, body: enabledBytes)

        let client = CompanyWorkClient(transport: transport, bearerProvider: { "test-platform-token" })
        let caps = try await client.fetchCapabilities()
        let companyID = try NativeID("c1111111-1111-4111-8111-111111111111")
        XCTAssertTrue(caps.isEnabled(for: companyID))

        let requests = await transport.recordedRequests()
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests[0].url?.path, "/api/matrix/v1/company-capabilities")
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Atum-Company-Work"), "1")
        XCTAssertNil(requests[0].value(forHTTPHeaderField: "Atum-Company-Invites"))
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Authorization"), "Bearer test-platform-token")

        // Reserved & unsupported actions must refuse client-side with zero network calls.
        XCTAssertThrowsError(try client.rejectUnsupportedActionKind(.allowOnce)) { err in
            XCTAssertEqual(err as? CompanyWorkClientError, .reservedKindNotEnabled(.allowOnce))
        }
        XCTAssertThrowsError(try client.rejectUnsupportedActionKind(.answer)) { err in
            XCTAssertEqual(err as? CompanyWorkClientError, .reservedKindNotEnabled(.answer))
        }
        XCTAssertThrowsError(try client.rejectUnsupportedActionKind(.stop)) { err in
            XCTAssertEqual(err as? CompanyWorkClientError, .actionUnsupportedOnMobile(.stop))
        }
        let requestsAfter = await transport.recordedRequests()
        XCTAssertEqual(requestsAfter.count, 1)
    }

    func testClientEnforcesZeroSkewReadAssertionExpiryAndDoorAuthScheme() async throws {
        let transport = RecordingHTTPTransport()
        let softwareKeys = SoftwareP256KeyStore()
        try softwareKeys.create(.identity)
        let deviceID = try NativeID("c6666666-6666-4666-8666-666666666661")
        let signer = try PhoneApprovalCompanyWorkSigner(deviceID: deviceID, enrollmentEpoch: 4, keyStore: softwareKeys)
        let client = CompanyWorkClient(transport: transport, bearerProvider: { "platform-oauth-secret-must-not-leak" })

        let companyID = try NativeID("c1111111-1111-4111-8111-111111111111")
        let designationID = try NativeID("c3333333-3333-4333-8333-333333333333")
        let now = Date(timeIntervalSince1970: 1_797_200_000)

        let mintJSON = try Self.makeSyntheticMintResponseJSON(
            iat: 1_797_200_000,
            exp: 1_797_200_060,
            companyID: companyID.rawValue,
            designationID: designationID.rawValue,
            clientID: deviceID.rawValue,
            keyID: try await signer.clientIdentity().identityKeyID
        )
        await transport.enqueue(status: 200, body: mintJSON)
        let firstPageData = try fixtureData("fixtures/door/threads-first-page.response.accept.json")
        await transport.enqueue(status: 200, body: firstPageData)

        let assertion = try await client.mintReadAssertion(
            companyID: companyID,
            designationID: designationID,
            signer: signer,
            nonce: "Y3dfbm9uY2VfbWludF8wMDAx",
            now: now
        )

        // Valid at exp - 1s
        let page = try await client.fetchThreads(
            assertion: assertion,
            group: .needsYou,
            cursor: nil,
            now: Date(timeIntervalSince1970: 1_797_200_059)
        )
        XCTAssertEqual(page.threads.count, 1)

        // Verify Door request uses AtumCompanyWork scheme and NEVER carries Platform OAuth bearer.
        let recorded = await transport.recordedRequests()
        XCTAssertEqual(recorded.count, 2)
        let doorAuth = try XCTUnwrap(recorded[1].value(forHTTPHeaderField: "Authorization"))
        XCTAssertTrue(doorAuth.hasPrefix("AtumCompanyWork "))
        XCTAssertFalse(doorAuth.contains("Bearer"))
        XCTAssertFalse(doorAuth.contains("platform-oauth-secret"))
        XCTAssertEqual(recorded[1].value(forHTTPHeaderField: "x-atum-company-work-contract"), "1")
        XCTAssertFalse(recorded[1].url?.absoluteString.contains("ifView") ?? true)

        // Strict zero-skew company expiry: reject at exact `now == exp` with zero network call.
        do {
            _ = try await client.fetchThreads(
                assertion: assertion,
                group: .needsYou,
                cursor: nil,
                now: Date(timeIntervalSince1970: 1_797_200_060)
            )
            XCTFail("Expected assertionExpired at exact exp")
        } catch let err as CompanyWorkClientError {
            XCTAssertEqual(err, .assertionExpired)
        }
        let recordedAfter = await transport.recordedRequests()
        XCTAssertEqual(recordedAfter.count, 2)
    }

    func testReplyCannotCrossDoorOriginsOrCarryPlatformCredentials() async throws {
        let header = try fixtureJSON("fixtures/assertion/header.accept.json")
        let read = try fixtureJSON("fixtures/assertion/read-claims.accept.json")
        let claims = try fixtureJSON("fixtures/assertion/ticket-reply-claims.accept.json")
        let act = try XCTUnwrap(claims["act"] as? [String: Any])
        let req = try CompanyWorkTicketIssueRequest.decode(fixtureData("fixtures/platform/ticket-reply.request.accept.json"))
        guard case let .reply(action, sig) = req else { return XCTFail("Expected reply") }
        let origin = "https://cw-host-a.work-tunnel.atum.test"
        let now = Date(timeIntervalSince1970: 1_797_200_000)
        let mint: [String: Any] = [
            "assertion": try Self.assembleCompactToken(header: header, payload: read),
            "expiresAt": try XCTUnwrap(read["exp"]), "endpoint": origin
        ]
        let assertion = try CompanyWorkValidatedReadAssertion(
            response: CompanyWorkMintResponse.decode(JSONSerialization.data(withJSONObject: mint)),
            expectedCompanyID: action.company, expectedDesignationID: action.designation.id, now: now
        )
        let transport = RecordingHTTPTransport()
        let client = CompanyWorkClient(transport: transport, bearerProvider: { throw CompanyWorkClientError.unauthorized })
        await transport.enqueue(status: 200, body: try fixtureData("fixtures/door/reply-started.response.accept.json"))
        for destination in ["https://other.test", origin] {
            let json: [String: Any] = [
                "ticket": try Self.assembleCompactToken(header: header, payload: claims),
                "ticketId": try XCTUnwrap(act["ticket"]), "actionId": action.actionId.rawValue,
                "kind": "Reply", "digest": try XCTUnwrap(act["digest"]),
                "expiresAt": try XCTUnwrap(claims["exp"]), "stampedAt": try XCTUnwrap(claims["stampedAt"]),
                "endpoint": destination
            ]
            let ticket = try CompanyWorkTicketIssueResponse.decode(JSONSerialization.data(withJSONObject: json))
            let envelope = CompanyWorkSignedTicketEnvelope(action: action, signature: sig,
                                                           preimageDigest: ticket.digest, ticketResponse: ticket)
            do {
                _ = try await client.submitReply(assertion: assertion, ticketEnvelope: envelope,
                    text: "Please run pnpm test and share the summary.", now: now)
                XCTAssertEqual(destination, origin)
            } catch CompanyWorkClientError.invalidRequest {
                XCTAssertNotEqual(destination, origin)
            }
        }
        let requests = await transport.recordedRequests()
        XCTAssertEqual(requests.count, 1)
        let sent = try XCTUnwrap(requests.first)
        XCTAssertEqual(sent.value(forHTTPHeaderField: "Authorization"), "AtumCompanyWork \(assertion.rawToken)")
        XCTAssertFalse(sent.httpShouldHandleCookies)
        XCTAssertEqual(sent.value(forHTTPHeaderField: "Cache-Control"), "no-store")
        XCTAssertEqual(sent.url?.host, assertion.endpointURL.host)
    }

    // MARK: - Dynamic Synthetic JWT Builders (Zero Literal JWTs in Source)

    static func makeSyntheticMintResponseJSON(iat: Int64,
                                              exp: Int64,
                                              companyID: String,
                                              designationID: String,
                                              clientID: String,
                                              keyID: String) throws -> Data {
        let header: [String: Any] = [
            "alg": "EdDSA",
            "typ": "atum-company-work+jwt",
            "kid": "VjdyI7ZhZrL7AxXeQ4z-Yi2IHUEzqhazeBogRLX7FMw"
        ]
        let claims: [String: Any] = [
            "iss": "https://api.atum.test",
            "aud": "atum-company-work:c5555555-5555-4555-8555-555555555551",
            "sub": "mref_alice_company_work_test_00000000000001",
            "iat": iat,
            "exp": exp,
            "jti": "c9999999-9999-4999-8999-999999999991",
            "space": "company",
            "purpose": "read",
            "company": companyID,
            "cgen": 41,
            "inc": 3,
            "host": ["id": "c5555555-5555-4555-8555-555555555551", "epoch": 3, "link": 12],
            "designation": ["id": designationID, "epoch": 2, "agen": 5],
            "env": "c7777777-7777-4777-8777-777777777777",
            "authority": "reply",
            "client": ["kind": "ios", "id": clientID, "epoch": 4, "jkt": keyID]
        ]
        let compact = try assembleCompactToken(header: header, payload: claims)
        let response: [String: Any] = [
            "assertion": compact,
            "expiresAt": exp,
            "endpoint": "https://cw-host-a.work-tunnel.atum.test"
        ]
        return try JSONSerialization.data(withJSONObject: response, options: [.sortedKeys])
    }

    static func assembleCompactToken(header: [String: Any], payload: [String: Any]) throws -> String {
        let headerBytes = try JSONSerialization.data(withJSONObject: header, options: [.sortedKeys])
        let payloadBytes = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        let sigBytes = Data(repeating: 0x42, count: 64)
        return [headerBytes.phoneBase64URL, payloadBytes.phoneBase64URL, sigBytes.phoneBase64URL].joined(separator: ".")
    }
}

// MARK: - Test Doubles

final class SoftwareP256KeyStore: PhoneApprovalKeyStore, @unchecked Sendable {
    private var keys: [PhoneKeyRole: P256.Signing.PrivateKey] = [:]

    func create(_ role: PhoneKeyRole) throws {
        keys[role] = P256.Signing.PrivateKey()
    }

    func publicKey(_ role: PhoneKeyRole) throws -> Data {
        guard let key = keys[role] else { throw PhoneApprovalFailure.setupRequired }
        return key.publicKey.derRepresentation
    }

    func sign(_ bytes: Data, role: PhoneKeyRole, reason: String) throws -> Data {
        guard let key = keys[role] else { throw PhoneApprovalFailure.setupRequired }
        return try key.signature(for: bytes).rawRepresentation
    }

    func remove(_ role: PhoneKeyRole) throws {
        keys.removeValue(forKey: role)
    }
}

actor RecordingHTTPTransport: CompanyWorkHTTPTransport {
    private var queue: [(Int, Data)] = []
    private var requests: [URLRequest] = []

    func enqueue(status: Int, body: Data) {
        queue.append((status, body))
    }

    func recordedRequests() -> [URLRequest] {
        requests
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        guard !queue.isEmpty else {
            throw URLError(.cannotConnectToHost)
        }
        let (status, body) = queue.removeFirst()
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://api.atum.test")!,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        return (body, response)
    }
}
