import AtumChat
import CryptoKit
import Foundation
import XCTest
@testable import AtumNativeAPI

final class MobileWorkContractFixtureTests: XCTestCase {
    // MARK: - Pack Helpers

    private func packURL(_ name: String) throws -> URL {
        try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: nil), "Missing resource pack \(name)")
    }

    private func packData(_ pack: String, _ relativePath: String) throws -> Data {
        try Data(contentsOf: packURL(pack).appendingPathComponent(relativePath))
    }

    private func packJSON(_ pack: String, _ relativePath: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: try packData(pack, relativePath)) as? [String: Any])
    }

    private func verifyPackPin(pack: String, expectedDigest: String, expectedContractID: String) throws {
        let pinned = String(decoding: try packData(pack, "PINNED-SHA256"), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(pinned, expectedDigest, "\(pack) PINNED-SHA256 mismatch")

        let contract = try packJSON(pack, "contract.json")
        XCTAssertEqual(contract["contract_id"] as? String, expectedContractID)
        let packFiles = try XCTUnwrap(contract["pack_files"] as? [String])
        var hash = SHA256()
        for file in packFiles {
            let name = Data(file.utf8)
            let body = try packData(pack, file)
            hash.update(data: bigEndian(UInt32(name.count)))
            hash.update(data: name)
            hash.update(data: bigEndian(UInt64(body.count)))
            hash.update(data: body)
        }
        let computed = hash.finalize().map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(computed, expectedDigest, "\(pack) byte-for-byte SHA-256 mismatch")
    }

    private func bigEndian<T: FixedWidthInteger>(_ value: T) -> Data {
        var be = value.bigEndian
        return withUnsafeBytes(of: &be) { Data($0) }
    }

    // MARK: - 1. Exact PINNED-SHA256 Byte-for-Byte Verification (All 3 Frozen Packs)

    func testAllThreeFrozenPlatformPacksMatchPinnedSHA256ByteForByte() throws {
        try verifyPackPin(
            pack: "work-phone-v1",
            expectedDigest: MobileWorkContract.workPhonePackSHA256,
            expectedContractID: "atum.work-phone"
        )
        try verifyPackPin(
            pack: "mobile-native-api-v1.6",
            expectedDigest: MobileWorkContract.mobileNativeAPIV16PackSHA256,
            expectedContractID: "atum.mobile-native-api"
        )
        try verifyPackPin(
            pack: "work-route-v1.7",
            expectedDigest: MobileWorkContract.workRouteV17PackSHA256,
            expectedContractID: "atum.work-route"
        )
    }

    // MARK: - 2. `mobile-native-api/v1.6` `/me` B-3 & Fail-Closed Capability Gates

    func testMobileNativeAPIV16AllFixturesAndByteIdentityB1ThroughB6() throws {
        let pack = "mobile-native-api-v1.6"
        let contract = try packJSON(pack, "contract.json")
        let fixtures = try XCTUnwrap(contract["fixtures"] as? [[String: Any]])
        var accepted = 0
        var rejected = 0

        for fixture in fixtures {
            let message = try XCTUnwrap(fixture["message"] as? String)
            let file = try XCTUnwrap(fixture["file"] as? String)
            let expect = try XCTUnwrap(fixture["expect"] as? String)
            let data = try packData(pack, file)
            switch message {
            case "me.native.response":
                let ok = (try? MobileWorkNativeMeResponse.decode(data)) != nil
                XCTAssertEqual(ok, expect == "accept", "\(file) should be \(expect)ed")
            case "me.browser.response":
                let ok = (try? MobileWorkBrowserMeResponse.decode(data)) != nil
                XCTAssertEqual(ok, expect == "accept", "\(file) should be \(expect)ed")
            case "vector.me_byte_identity":
                let vector = try packJSON(pack, file)
                let cases = try XCTUnwrap(vector["cases"] as? [[String: Any]])
                XCTAssertGreaterThanOrEqual(cases.count, 8)
                var byID: [String: String] = [:]
                for entry in cases {
                    let id = try XCTUnwrap(entry["id"] as? String)
                    let caller = try XCTUnwrap(entry["caller"] as? String)
                    let body = try XCTUnwrap(entry["body"] as? [String: Any])
                    let bodyData = try JSONSerialization.data(withJSONObject: body)
                    if caller == "native" {
                        _ = try MobileWorkNativeMeResponse.decode(bodyData)
                    } else {
                        _ = try MobileWorkBrowserMeResponse.decode(bodyData)
                    }
                    byID[id] = try XCTUnwrap(entry["compactJsonSha256"] as? String)
                }
                // B-1 == B-2 (native without header is byte-identical regardless of flag)
                XCTAssertEqual(byID["B-1"], byID["B-2"])
                // B-3 across all 4 browser header/flag combinations is byte-identical
                XCTAssertEqual(byID["B-3-absent-off"], byID["B-3-absent-on"])
                XCTAssertEqual(byID["B-3-absent-off"], byID["B-3-present-off"])
                XCTAssertEqual(byID["B-3-absent-off"], byID["B-3-present-on"])
            default:
                XCTFail("Unexpected message \(message)")
            }
            if expect == "accept" { accepted += 1 } else { rejected += 1 }
        }
        XCTAssertEqual(accepted, 14)
        XCTAssertEqual(rejected, 4)
    }

    func testCapabilityGateFailsClosedAcrossAllFourCombinationsAndNegotiatesContractV1() throws {
        // RD-7: `.work` is compiled in and gated strictly by server contract v1 + entitlement.
        XCTAssertTrue(RedesignGate.releaseFeatures.contains(.work))
        XCTAssertEqual(RedesignFeature.work.contract, .server(supported: [1]))

        let pack = "mobile-native-api-v1.6"
        let headerAbsent = try MobileWorkNativeMeResponse.decode(
            try packData(pack, "fixtures/me/native.b1-header-absent-flag-off.accept.json")
        )
        let flagOff = try MobileWorkNativeMeResponse.decode(
            try packData(pack, "fixtures/me/native.b6-header-present-flag-off.accept.json")
        )
        let notEntitled = try MobileWorkNativeMeResponse.decode(
            try packData(pack, "fixtures/me/native.header-present-enabled-not-entitled.accept.json")
        )
        let entitled = try MobileWorkNativeMeResponse.decode(
            try packData(pack, "fixtures/me/native.header-present-enabled-entitled.accept.json")
        )

        // When `.work` is explicitly excluded from `compiledIn`, ALL 4 stay `.notInThisBuild`.
        for me in [headerAbsent, flagOff, notEntitled, entitled] {
            XCTAssertEqual(
                MobileWorkCapabilityGate.evaluate(me: me, accountSignedIn: true, space: .personal, compiledIn: []),
                .off(.notInThisBuild)
            )
            let offGate = MobileWorkCapabilityGate.redesignGate(me: me, accountSignedIn: true, compiledIn: [])
            XCTAssertFalse(offGate.isAvailable(.work, space: .personal))
        }

        // With default releaseFeatures (`.work` compiled in + contract v1):
        // 1. Header absent -> off
        XCTAssertEqual(
            MobileWorkCapabilityGate.evaluate(me: headerAbsent, accountSignedIn: true, space: .personal),
            .off(.capabilityAbsent)
        )
        XCTAssertFalse(MobileWorkCapabilityGate.redesignGate(me: headerAbsent, accountSignedIn: true).isAvailable(.work, space: .personal))
        // 2. Flag off (account: {}) -> off
        XCTAssertEqual(
            MobileWorkCapabilityGate.evaluate(me: flagOff, accountSignedIn: true, space: .personal),
            .off(.capabilityAbsent)
        )
        XCTAssertFalse(MobileWorkCapabilityGate.redesignGate(me: flagOff, accountSignedIn: true).isAvailable(.work, space: .personal))
        // 3. Enabled but entitled: false (public/App Review) -> off
        XCTAssertEqual(
            MobileWorkCapabilityGate.evaluate(me: notEntitled, accountSignedIn: true, space: .personal),
            .off(.notEntitled)
        )
        XCTAssertFalse(MobileWorkCapabilityGate.redesignGate(me: notEntitled, accountSignedIn: true).isAvailable(.work, space: .personal))
        // 4. Enabled & entitled: true, personal space, signed in -> enabled; company space or signed out -> off
        XCTAssertEqual(
            MobileWorkCapabilityGate.evaluate(me: entitled, accountSignedIn: true, space: .personal),
            .enabled(revision: "cap-rev-1")
        )
        let liveGate = MobileWorkCapabilityGate.redesignGate(me: entitled, accountSignedIn: true)
        XCTAssertTrue(liveGate.isAvailable(.work, space: .personal))
        XCTAssertFalse(liveGate.isAvailable(.work, space: .company))
        XCTAssertEqual(
            MobileWorkCapabilityGate.evaluate(me: entitled, accountSignedIn: true, space: .company),
            .off(.spaceDisallowed)
        )
        XCTAssertEqual(
            MobileWorkCapabilityGate.evaluate(me: entitled, accountSignedIn: false, space: .personal),
            .off(.accountUnavailable)
        )
    }

    // MARK: - 3. `work-route/v1.7` HostStatement, `difference_bounds`, & `x-atum-invariants`

    func testWorkRouteV17AllFixturesAndSchemaInvariants() throws {
        let pack = "work-route-v1.7"
        let contract = try packJSON(pack, "contract.json")
        let fixtures = try XCTUnwrap(contract["fixtures"] as? [[String: Any]])
        var accepted = 0
        var rejected = 0

        for fixture in fixtures {
            guard let message = fixture["message"] as? String, message.hasPrefix("work.1.7.") else { continue }
            let file = try XCTUnwrap(fixture["file"] as? String)
            let expect = try XCTUnwrap(fixture["expect"] as? String)
            let data = try packData(pack, file)
            let ok = decodeWorkRoute17(message: message, data: data)
            XCTAssertEqual(ok, expect == "accept", "\(file) (\(message)) must be \(expect)ed")
            if expect == "accept" { accepted += 1 } else { rejected += 1 }
        }
        XCTAssertEqual(accepted, 15)
        XCTAssertEqual(rejected, 12)

        // Validate `x-atum-invariants` directly from `work-route-v1.7/schemas.json`.
        let schemas = try packJSON(pack, "schemas.json")
        let hostSetSchema = try XCTUnwrap(schemas["WorkPhoneHostSetRequestSchema"] as? [String: Any])
        let rawInvariants = try XCTUnwrap(hostSetSchema["x-atum-invariants"])
        let invariantsData = try JSONSerialization.data(withJSONObject: rawInvariants)
        let invariants = try NativeAPI.decode([MobileWorkSchemaInvariant].self, from: invariantsData)
        XCTAssertEqual(invariants.map(\.id), ["wp_host_statement_lifetime_bounds", "wp_host_statement_ttl_matches"])

        let validHostSet = try packJSON(pack, "fixtures/1.7/host-set.request.accept.json")
        for inv in invariants {
            XCTAssertTrue(inv.satisfied(by: validHostSet), "\(inv.id) must accept valid host-set")
        }
        for badFile in [
            "fixtures/1.7/host-set-exp-not-after-iat.request.reject.json",
            "fixtures/1.7/host-set-lifetime-negative.request.reject.json",
            "fixtures/1.7/host-set-lifetime-overlong.request.reject.json",
            "fixtures/1.7/host-set-lifetime-zero.request.reject.json",
            "fixtures/1.7/host-set-overlong-ttl.request.reject.json",
        ] {
            let badObj = try packJSON(pack, badFile)
            XCTAssertFalse(invariants.allSatisfy { $0.satisfied(by: badObj) },
                           "\(badFile) must fail x-atum-invariants")
        }
    }

    private func decodeWorkRoute17(message: String, data: Data) -> Bool {
        do {
            switch message {
            case "work.1.7.phone_host_set.request": _ = try MobileWorkHostSetRequest.decode(data)
            case "work.1.7.phone_host_set.response": _ = try MobileWorkHostSetResponse.decode(data)
            case "work.1.7.phone_host_clear.request": _ = try MobileWorkHostClearRequest.decode(data)
            case "work.1.7.phone_host_clear.response": _ = try MobileWorkHostClearResponse.decode(data)
            case "work.1.7.phone_directory_read.request": _ = try MobileWorkDirectoryReadRequest.decode(data)
            case "work.1.7.phone_directory_read.response": _ = try MobileWorkDirectoryReadResponse.decode(data)
            case "work.1.7.project_classify.request": _ = try MobileWorkProjectClassifyRequest.decode(data)
            case "work.1.7.project_classify.response": _ = try MobileWorkProjectClassifyResponse.decode(data)
            case "work.1.7.project_classification_clear.request": _ = try MobileWorkProjectClassificationClearRequest.decode(data)
            case "work.1.7.project_classification_clear.response": _ = try MobileWorkProjectClassificationClearResponse.decode(data)
            case "work.1.7.project_classifications_read.request": _ = try MobileWorkProjectClassificationsReadRequest.decode(data)
            case "work.1.7.project_classifications_read.response": _ = try MobileWorkProjectClassificationsReadResponse.decode(data)
            default: return false
            }
            return true
        } catch {
            return false
        }
    }

    // MARK: - 4. `work-phone/v1` All 115 Fixtures (Messages + Challenge Lifecycle Machine)

    func testWorkPhoneV1AllMessageAndStateMachineFixtures() throws {
        let pack = "work-phone-v1"
        let contract = try packJSON(pack, "contract.json")
        let fixtures = try XCTUnwrap(contract["fixtures"] as? [[String: Any]])
        var testedMessages = 0
        var testedMachines = 0

        for fixture in fixtures {
            let file = try XCTUnwrap(fixture["file"] as? String)
            let expect = try XCTUnwrap(fixture["expect"] as? String)
            let data = try packData(pack, file)
            if let machine = fixture["machine"] as? String {
                XCTAssertEqual(machine, "challenge_lifecycle")
                let ok = validateChallengeSequence(data: data)
                XCTAssertEqual(ok, expect == "accept", "\(file) machine sequence must be \(expect)ed")
                testedMachines += 1
                continue
            }
            let message = try XCTUnwrap(fixture["message"] as? String)
            if message.hasPrefix("vector.") { continue }
            let ok = decodeWorkPhoneMessage(message: message, data: data)
            XCTAssertEqual(ok, expect == "accept", "\(file) (\(message)) must be \(expect)ed")
            testedMessages += 1
        }
        XCTAssertEqual(testedMessages, 102)
        XCTAssertEqual(testedMachines, 7)
    }

    private func decodeWorkPhoneMessage(message: String, data: Data) -> Bool {
        do {
            switch message {
            case "assertion.header": _ = try MobileWorkAssertionHeader.decode(data)
            case "assertion.claims": _ = try MobileWorkAssertionClaims.decode(data)
            case "platform.register.request": _ = try MobileWorkPhoneRegisterRequest.decode(data)
            case "platform.register.response": _ = try MobileWorkPhoneRegisterResponse.decode(data)
            case "platform.revoke.response": _ = try MobileWorkPhoneRevokeResponse.decode(data)
            case "platform.hosts.response": _ = try MobileWorkHostsResponse.decode(data)
            case "platform.mint.request": _ = try MobileWorkMintRequest.decode(data)
            case "platform.mint.response": _ = try MobileWorkMintResponse.decode(data)
            case "platform.jwks.response": _ = try MobileWorkJWKSResponse.decode(data)
            case "platform.error.response": _ = try MobileWorkPlatformError.decode(data)
            case "door.status.response": _ = try MobileWorkDoorStatusResponse.decode(data)
            case "door.threads.query": _ = try MobileWorkThreadsQuery.decode(data)
            case "door.threads.first_page.response": _ = try MobileWorkThreadsFirstPageResponse.decode(data)
            case "door.threads.next_page.response": _ = try MobileWorkThreadsNextPageResponse.decode(data)
            case "door.thread_detail.response": _ = try MobileWorkThreadDetailResponse.decode(data)
            case "door.thread_history.response": _ = try MobileWorkThreadHistoryResponse.decode(data)
            case "door.events.response": _ = try MobileWorkEventsResponse.decode(data)
            case "door.request_item": _ = try MobileWorkRequestItem.decode(data)
            case "door.cursor.payload": _ = try MobileWorkCursorPayload.decode(data)
            case "door.reply.request": _ = try MobileWorkReplyRequest.decode(data)
            case "door.reply.response": _ = try MobileWorkReplyResponse.decode(data)
            case "door.answer.request": _ = try MobileWorkAnswerRequest.decode(data)
            case "door.answer.response": _ = try MobileWorkAnswerResponse.decode(data)
            case "door.challenge.request": _ = try MobileWorkChallengeRequest.decode(data)
            case "door.challenge.response": _ = try MobileWorkChallengeResponse.decode(data)
            case "door.decision.request": _ = try MobileWorkDecisionRequest.decode(data)
            case "door.decision.response": _ = try MobileWorkDecisionResponse.decode(data)
            case "door.error.response": _ = try MobileWorkDoorError.decode(data)
            default: return false
            }
            return true
        } catch {
            return false
        }
    }

    private func validateChallengeSequence(data: Data) -> Bool {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let steps = obj["steps"] as? [[String: Any]], !steps.isEmpty else { return false }
        var expectedCurrent: MobileWorkChallengeLifecycleState = .live
        for step in steps {
            guard let fromRaw = step["from"] as? String,
                  let fromState = MobileWorkChallengeLifecycleState(rawValue: fromRaw),
                  fromState == expectedCurrent,
                  let eventRaw = step["event"] as? String,
                  let event = MobileWorkChallengeLifecycleState.Event(rawValue: eventRaw),
                  let toRaw = step["to"] as? String,
                  let expectedTo = MobileWorkChallengeLifecycleState(rawValue: toRaw),
                  let next = fromState.next(on: event),
                  next == expectedTo else { return false }
            expectedCurrent = next
        }
        return true
    }

    // MARK: - 5. Exact-Byte Cryptographic Vectors (`work-phone-v1/fixtures/vectors/*`)

    func testSignatureVectorsP256AndEd25519ExactByteParity() throws {
        let vec = try packJSON("work-phone-v1", "fixtures/vectors/signatures.vectors.json")
        let publicKeys = try XCTUnwrap(vec["publicKeys"] as? [String: [String: Any]])
        let cases = try XCTUnwrap(vec["cases"] as? [[String: Any]])
        XCTAssertEqual(cases.count, 12)

        // Verify key IDs match SHA-256(SPKI) base64url.
        for (name, keyEntry) in publicKeys {
            let spki = try MobileWorkCrypto.decodeBase64URL(try XCTUnwrap(keyEntry["spkiB64u"] as? String))
            XCTAssertEqual(MobileWorkCrypto.keyID(spki: spki), keyEntry["kid"] as? String, "kid mismatch for \(name)")
        }

        for entry in cases {
            let id = try XCTUnwrap(entry["id"] as? String)
            let domain = try XCTUnwrap(MobileWorkSignedDomain(rawValue: try XCTUnwrap(entry["domain"] as? String)))
            let keyName = try XCTUnwrap(entry["keyName"] as? String)
            let payload = try XCTUnwrap(entry["payload"])
            let expectedUTF8 = try XCTUnwrap(entry["signedBytesUtf8"] as? String)
            let expectedSha = try XCTUnwrap(entry["signedBytesSha256"] as? String)
            let sig = try XCTUnwrap(entry["sig"] as? String)
            let tampered = try XCTUnwrap(entry["tamperedSig"] as? String)

            let builtBytes = try MobileWorkCrypto.signedBytes(domain: domain, payloadObject: payload)
            XCTAssertEqual(String(decoding: builtBytes, as: UTF8.self), expectedUTF8, "signedBytesUtf8 mismatch for \(id)")
            XCTAssertEqual(MobileWorkCrypto.sha256Hex(builtBytes), expectedSha, "signedBytesSha256 mismatch for \(id)")

            let spkiB64u = try XCTUnwrap(publicKeys[keyName]?["spkiB64u"] as? String)
            XCTAssertTrue(try MobileWorkCrypto.verifyP256(signatureB64u: sig, over: builtBytes, spkiB64u: spkiB64u),
                          "valid P-256 sig must verify for \(id)")
            XCTAssertFalse(try MobileWorkCrypto.verifyP256(signatureB64u: tampered, over: builtBytes, spkiB64u: spkiB64u),
                           "tampered P-256 sig must fail for \(id)")

            if let envSig = entry["environmentSig"] as? String,
               let tamperedEnvSig = entry["tamperedEnvironmentSig"] as? String,
               let envKeyName = entry["environmentKeyName"] as? String,
               let envPem = publicKeys[envKeyName]?["pem"] as? String {
                XCTAssertTrue(
                    try MobileWorkCrypto.verifyHostStatementEnvironmentSig(
                        signatureB64u: envSig, overSignedBytes: builtBytes, environmentKeyPem: envPem
                    ),
                    "valid Ed25519 environmentSig must verify for \(id)"
                )
                XCTAssertFalse(
                    try MobileWorkCrypto.verifyHostStatementEnvironmentSig(
                        signatureB64u: tamperedEnvSig, overSignedBytes: builtBytes, environmentKeyPem: envPem
                    ),
                    "tampered Ed25519 environmentSig must fail for \(id)"
                )
            }
        }
    }

    func testPairingCodeVectorsModuloBoundariesAndPreimages() throws {
        let vec = try packJSON("work-phone-v1", "fixtures/vectors/pairing-code.vectors.json")
        let boundaries = try XCTUnwrap(vec["moduloBoundaryCases"] as? [[String: Any]])
        for entry in boundaries {
            let u32 = UInt32(try XCTUnwrap(entry["uint32Be"] as? NSNumber).uint64Value)
            let expected = try XCTUnwrap(entry["code"] as? String)
            XCTAssertEqual(MobileWorkCrypto.formatPairingCode(uint32Be: u32), expected)
        }

        let cases = try XCTUnwrap(vec["preimageCases"] as? [[String: Any]])
        XCTAssertEqual(cases.count, 5)
        for entry in cases {
            let id = try XCTUnwrap(entry["id"] as? String)
            let result = try MobileWorkCrypto.pairingCode(
                phoneIdentitySPKIB64u: try XCTUnwrap(entry["phoneIdentitySpkiB64u"] as? String),
                phoneApprovalSPKIB64u: try XCTUnwrap(entry["phoneApprovalSpkiB64u"] as? String),
                macIdentitySPKIB64u: try XCTUnwrap(entry["macIdentitySpkiB64u"] as? String),
                deviceServiceID: try NativeID(try XCTUnwrap(entry["deviceServiceId"] as? String)),
                enrollmentEpoch: UInt32(try XCTUnwrap(entry["enrollmentEpoch"] as? NSNumber).uint64Value)
            )
            XCTAssertEqual(result.code, entry["code"] as? String, id)
            XCTAssertEqual(result.digestHex, entry["digestHex"] as? String, id)
            XCTAssertEqual(result.uint32Be, UInt32(try XCTUnwrap(entry["uint32Be"] as? NSNumber).uint64Value), id)
        }
    }

    func testApprovalEvidenceVectorsExactBytesAndUnprovenDenyOnly() throws {
        let vec = try packJSON("work-phone-v1", "fixtures/vectors/approval-evidence.vectors.json")
        let proven = try XCTUnwrap(vec["provenCases"] as? [[String: Any]])
        XCTAssertEqual(proven.count, 6)
        for entry in proven {
            let id = try XCTUnwrap(entry["id"] as? String)
            let input = try XCTUnwrap(entry["input"] as? [String: Any])
            let built = try XCTUnwrap(MobileWorkApprovalEvidence.canonicalize(parseCallbackInput(input)), id)
            XCTAssertEqual(String(decoding: built.canonicalBytes, as: UTF8.self), entry["canonical"] as? String, id)
            XCTAssertEqual(built.canonicalBytes.phoneBase64URL, entry["canonicalB64"] as? String, id)
            XCTAssertEqual(built.sha256, entry["sha256"] as? String, id)

            // Round-trip decodeAndVerify succeeds for valid sha256 and fails for tamperedSha256.
            let validWire = MobileWorkEvidenceWire(
                canonicalB64: try XCTUnwrap(entry["canonicalB64"] as? String),
                sha256: try XCTUnwrap(entry["sha256"] as? String)
            )
            let decoded = try MobileWorkApprovalEvidence.decodeAndVerify(wire: validWire)
            XCTAssertEqual(decoded, built, id)

            let tamperedWire = MobileWorkEvidenceWire(
                canonicalB64: try XCTUnwrap(entry["canonicalB64"] as? String),
                sha256: try XCTUnwrap(entry["tamperedSha256"] as? String)
            )
            XCTAssertThrowsError(try MobileWorkApprovalEvidence.decodeAndVerify(wire: tamperedWire), id) { error in
                XCTAssertEqual(error as? MobileWorkCryptoFailure, .evidenceDigestMismatch)
            }
        }

        let unproven = try XCTUnwrap(vec["unprovenDenyOnlyCases"] as? [[String: Any]])
        XCTAssertEqual(unproven.count, 6)
        for entry in unproven {
            let id = try XCTUnwrap(entry["id"] as? String)
            let input = try XCTUnwrap(entry["input"] as? [String: Any])
            XCTAssertNil(MobileWorkApprovalEvidence.canonicalize(parseCallbackInput(input)), id)
        }
    }

    func testQuestionAnswersVectorsExactDigestAndDraftRules() throws {
        let vec = try packJSON("work-phone-v1", "fixtures/vectors/question-answers.vectors.json")
        let wireReq = try XCTUnwrap(vec["wireAnswerRequest"] as? [String: Any])
        let rawUTF8 = try XCTUnwrap(wireReq["rawAnswersBytesUtf8"] as? String)
        let expectedSha = try XCTUnwrap(wireReq["answersSha256"] as? String)

        let wireAnswers: [String: MobileWorkQuestionAnswerValue] = [
            "q_targets": .selected([1, 0]),
            "q_notes": .custom("Use staging config"),
            "q_optional": .skipped,
        ]
        let serialized = try MobileWorkAnswerBuilder.encodeCanonicalAnswersJSON(
            wireAnswers, keyOrder: ["q_targets", "q_notes", "q_optional"]
        )
        XCTAssertEqual(String(decoding: serialized, as: UTF8.self), rawUTF8)
        XCTAssertEqual(MobileWorkCrypto.sha256Hex(serialized), expectedSha)

        // Accepted draft cases (A-9)
        let accepted = try XCTUnwrap(vec["acceptedCases"] as? [[String: Any]])
        XCTAssertEqual(accepted.count, 5)
        for entry in accepted {
            let id = try XCTUnwrap(entry["id"] as? String)
            let specs = parseQuestionSpecs(try XCTUnwrap(entry["questions"] as? [[String: Any]]))
            let answersData = try JSONSerialization.data(withJSONObject: try XCTUnwrap(entry["answers"]))
            let answers = try NativeAPI.decode([String: MobileWorkQuestionAnswerValue].self, from: answersData)
            let drafts = try MobileWorkAnswerBuilder.buildDrafts(questions: specs, answers: answers)
            let expectedDrafts = try XCTUnwrap(entry["expectedDrafts"] as? [String: [String: Any]])
            XCTAssertEqual(drafts.count, expectedDrafts.count, id)
            for (qID, expected) in expectedDrafts {
                XCTAssertEqual(drafts[qID]?.selectedOptionValues, expected["selectedOptionValues"] as? [String], id)
                XCTAssertEqual(drafts[qID]?.customAnswer, expected["customAnswer"] as? String, id)
            }
        }

        // Rejected cases (invalid_answer & D-8 answer_unsupported)
        let rejected = try XCTUnwrap(vec["rejectedCases"] as? [[String: Any]])
        XCTAssertEqual(rejected.count, 9)
        for entry in rejected {
            let id = try XCTUnwrap(entry["id"] as? String)
            let reason = try XCTUnwrap(entry["reason"] as? String)
            let phoneAnswerable = try XCTUnwrap(entry["phoneAnswerable"] as? Bool)
            let capability = try XCTUnwrap(entry["responseCapability"] as? String)
            let specs = parseQuestionSpecs(try XCTUnwrap(entry["questions"] as? [[String: Any]]))
            let answersData = try JSONSerialization.data(withJSONObject: try XCTUnwrap(entry["answers"]))
            if let decodedAnswers = try? NativeAPI.decode([String: MobileWorkQuestionAnswerValue].self, from: answersData) {
                XCTAssertThrowsError(
                    try MobileWorkAnswerBuilder.buildDrafts(
                        questions: specs, answers: decodedAnswers,
                        phoneAnswerable: phoneAnswerable, responseCapability: capability
                    ),
                    id
                ) { error in
                    if reason == "answer_unsupported" {
                        XCTAssertEqual(error as? MobileWorkCryptoFailure, .answerUnsupported, id)
                    } else {
                        if case .invalidAnswer = (error as? MobileWorkCryptoFailure) {
                            // expected
                        } else {
                            XCTFail("Expected invalidAnswer for \(id), got \(error)")
                        }
                    }
                }
            } else {
                // Wire decoder itself rejected malformed answer_value (e.g. mixed selected+custom or duplicate index).
                XCTAssertEqual(reason, "invalid_answer", id)
            }
        }
    }

    func testAssertionConformanceVectorsAndEdDSASignatures() throws {
        let vec = try packJSON("work-phone-v1", "fixtures/vectors/assertion-conformance.vectors.json")
        let jwksData = try JSONSerialization.data(withJSONObject: try XCTUnwrap(vec["jwks"]))
        let jwks = try MobileWorkJWKSResponse.decode(jwksData)

        let signedCases = try XCTUnwrap(vec["signedValidCases"] as? [[String: Any]])
        XCTAssertEqual(signedCases.count, 3)
        for entry in signedCases {
            let id = try XCTUnwrap(entry["id"] as? String)
            let jwt = try XCTUnwrap(entry["jwt"] as? String)
            let claims = try MobileWorkAssertionVerifier.verify(jwt: jwt, jwks: jwks, nowSeconds: 1_797_140_030)
            XCTAssertEqual(claims.purpose.rawValue, entry["purpose"] as? String, id)

            // Tampering the signature fails verification.
            let parts = jwt.split(separator: ".").map(String.init)
            let badSig = (parts[2].hasPrefix("A") ? "B" : "A") + parts[2].dropFirst()
            let tamperedJWT = "\(parts[0]).\(parts[1]).\(badSig)"
            XCTAssertThrowsError(
                try MobileWorkAssertionVerifier.verify(jwt: tamperedJWT, jwks: jwks, nowSeconds: 1_797_140_030)
            ) { error in
                XCTAssertEqual(error as? MobileWorkCryptoFailure, .invalidAssertion(.invalidSignature), id)
            }
        }

        let expectation = MobileWorkAssertionExpectation(
            issuer: "https://api.atum.test",
            owner: try NativeID("22222222-2222-4222-8222-222222222222"),
            purpose: .read,
            mac: MobileWorkMacRef(id: try NativeID("11111111-1111-4111-8111-111111111111"), epoch: 3, route: 7),
            env: try NativeID("33333333-3333-4333-8333-333333333333"),
            phone: MobileWorkPhoneRef(id: try NativeID("44444444-4444-4444-8444-444444444444"), epoch: 1),
            phoneIdentityKeyID: "scLgfb2QRcs5x75BckAor8ZFx5T4nq7gpmuY5zF3Btc",
            grantGen: 4,
            clsGen: 12
        )

        let matrix = try XCTUnwrap(vec["conformanceMatrix"] as? [[String: Any]])
        XCTAssertGreaterThanOrEqual(matrix.count, 18)
        for row in matrix {
            let id = try XCTUnwrap(row["id"] as? String)
            let expect = try XCTUnwrap(row["expect"] as? String)
            let nowSeconds = try XCTUnwrap(row["nowSeconds"] as? NSNumber).int64Value
            let headerData = try JSONSerialization.data(withJSONObject: try XCTUnwrap(row["header"]))
            let claimsData = try JSONSerialization.data(withJSONObject: try XCTUnwrap(row["claims"]))
            do {
                let header: MobileWorkAssertionHeader
                do { header = try MobileWorkAssertionHeader.decode(headerData) }
                catch { throw MobileWorkCryptoFailure.invalidAssertion(.invalidHeader) }
                let claims: MobileWorkAssertionClaims
                do { claims = try MobileWorkAssertionClaims.decode(claimsData) }
                catch { throw MobileWorkCryptoFailure.invalidAssertion(.invalidClaims) }
                try MobileWorkAssertionVerifier.validate(
                    header: header, claims: claims, nowSeconds: nowSeconds, expectation: expectation
                )
                XCTAssertEqual(expect, "accept", "\(id) unexpectedly accepted")
            } catch let MobileWorkCryptoFailure.invalidAssertion(reason) {
                XCTAssertEqual(expect, "reject", "\(id) unexpectedly rejected with \(reason)")
                XCTAssertEqual(reason.rawValue, row["expectedReason"] as? String, id)
            }
        }
    }

    func testReceiptRecoveryVectorsAstraR3Semantics() throws {
        let vec = try packJSON("work-phone-v1", "fixtures/vectors/receipt-recovery.vectors.json")
        let cases = try XCTUnwrap(vec["cases"] as? [[String: Any]])
        XCTAssertEqual(cases.count, 6)
        for entry in cases {
            let id = try XCTUnwrap(entry["caseId"] as? String)
            let kind = try XCTUnwrap(entry["actionKind"] as? String)
            let status = try XCTUnwrap(entry["receiptStatus"] as? String)
            let responseData = try JSONSerialization.data(withJSONObject: try XCTUnwrap(entry["response"]))
            if status == "rejected" {
                let err = try MobileWorkDoorError.decode(responseData)
                if case let .alreadyResolved(_, resolver) = err {
                    XCTAssertEqual(resolver, .elsewhere, "Rejected receipt must NEVER credit this_phone (\(id))")
                }
            } else {
                switch kind {
                case "reply":
                    let res = try MobileWorkReplyResponse.decode(responseData)
                    let eventsAvail = try XCTUnwrap(entry["eventsAvailable"] as? Bool)
                    if eventsAvail {
                        if case .recorded = res {} else { XCTFail(id) }
                    } else {
                        if case .unknownCommitted = res {} else { XCTFail(id) }
                    }
                case "decision":
                    let res = try MobileWorkDecisionResponse.decode(responseData)
                    let eventsAvail = try XCTUnwrap(entry["eventsAvailable"] as? Bool)
                    if eventsAvail {
                        if case .recorded = res {} else { XCTFail(id) }
                    } else {
                        if case .unknownCommitted = res {} else { XCTFail(id) }
                    }
                default:
                    XCTFail("Unexpected kind \(kind)")
                }
            }
        }
    }

    // MARK: - Vector Input Parsers

    private func parseCallbackInput(_ input: [String: Any]) -> MobileWorkApprovalEvidence.ProvenCallbackInput {
        let cb = input["callback"] as? String ?? ""
        let req = input["request"] as? String ?? ""
        switch cb {
        case "codex_modern":
            return .codexModern(
                request: req,
                kind: input["kind"] as? String,
                command: input["command"] as? String,
                cwd: input["cwd"] as? String,
                reason: input["reason"] as? String,
                hasNetworkApprovalContext: input["networkApprovalContext"] != nil
            )
        case "codex_legacy":
            return .codexLegacy(
                request: req,
                command: input["command"] as? [String] ?? [],
                cwd: input["cwd"] as? String,
                reason: input["reason"] as? String
            )
        default:
            let toolInput = input["toolInput"] as? [String: Any] ?? [:]
            return .claudeTool(
                request: req,
                toolName: input["toolName"] as? String ?? "",
                cwd: input["cwd"] as? String,
                toolInputKeys: Set(toolInput.keys),
                command: toolInput["command"] as? String,
                description: toolInput["description"] as? String,
                timeoutMs: (toolInput["timeout"] as? NSNumber)?.int64Value,
                runInBackground: toolInput["run_in_background"] as? Bool
            )
        }
    }

    private func parseQuestionSpecs(_ raw: [[String: Any]]) -> [MobileWorkQuestionSpec] {
        raw.map { q in
            let options = (q["options"] as? [[String: Any]] ?? []).map { opt in
                MobileWorkQuestionSpec.Option(label: opt["label"] as? String ?? "", value: opt["value"] as? String)
            }
            return MobileWorkQuestionSpec(
                id: q["id"] as? String ?? "",
                multiSelect: q["multiSelect"] as? Bool ?? false,
                required: q["required"] as? Bool ?? true,
                allowCustomAnswer: q["allowCustomAnswer"] as? Bool,
                options: options
            )
        }
    }
}
