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
}
