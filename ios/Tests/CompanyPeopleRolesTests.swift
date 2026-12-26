import Foundation
import XCTest
@testable import AtumNativeAPI

@available(macOS 14.0, *)
final class CompanyPeopleRolesTests: XCTestCase {
    private static let companyID = try! NativeID("11111111-1111-4111-8111-111111111111")
    private static let otherCompanyID = try! NativeID("99999999-9999-4999-8999-999999999999")
    private static let channelID = try! NativeID("22222222-2222-4222-8222-222222222222")
    private static let memberRefA = String(repeating: "A", count: 43)
    private static let memberRefB = String(repeating: "B", count: 43)
    private static let memberRefC = String(repeating: "C", count: 43)
    private static let snapshotDigest = String(repeating: "ab", count: 32)
    private static let otherSnapshotDigest = String(repeating: "cd", count: 32)

    override func tearDown() {
        CompanyPeopleRolesURLProtocol.state.reset()
        super.tearDown()
    }

    // MARK: - 1. Wire Model & Strict Unknown-Field Rejection Tests

    func testDecodeValidPeopleRolesResponseAndRoundTrip() throws {
        let json = """
        {
          "schemaVersion": 1,
          "companyId": "\(Self.companyID.rawValue)",
          "viewer": { "memberRef": "\(Self.memberRefA)", "role": "member" },
          "snapshotDigest": "\(Self.snapshotDigest)",
          "people": [
            {
              "memberRef": "\(Self.memberRefA)",
              "role": "member",
              "channelLeadOf": [],
              "title": null,
              "reportsTo": "\(Self.memberRefB)",
              "descriptionRevision": 0
            },
            {
              "memberRef": "\(Self.memberRefB)",
              "role": "admin",
              "channelLeadOf": [{ "channelId": "\(Self.channelID.rawValue)", "revision": 2 }],
              "title": "Engineering manager",
              "reportsTo": null,
              "descriptionRevision": 4
            },
            {
              "memberRef": "\(Self.memberRefC)",
              "role": "owner",
              "channelLeadOf": [],
              "title": "Founder",
              "reportsTo": null,
              "descriptionRevision": 1
            }
          ]
        }
        """
        let decoded = try CompanyPeopleRolesWire.decodePlatform(
            CompanyPeopleRolesResponse.self,
            from: Data(json.utf8)
        )
        XCTAssertEqual(decoded.schemaVersion, 1)
        XCTAssertEqual(decoded.companyId, Self.companyID)
        XCTAssertEqual(decoded.viewer.memberRef, Self.memberRefA)
        XCTAssertEqual(decoded.viewer.role, .member)
        XCTAssertFalse(decoded.viewer.canEditDescriptions)
        XCTAssertEqual(decoded.snapshotDigest, Self.snapshotDigest)
        XCTAssertEqual(decoded.people.count, 3)
        XCTAssertEqual(decoded.people[0].role, .member)
        XCTAssertNil(decoded.people[0].title)
        XCTAssertEqual(decoded.people[0].reportsTo, Self.memberRefB)
        XCTAssertEqual(decoded.people[0].descriptionRevision, 0)
        XCTAssertEqual(decoded.people[1].role, .admin)
        XCTAssertEqual(decoded.people[1].channelLeadOf, [try CompanyChannelLeadEntry(channelId: Self.channelID, revision: 2)])
        XCTAssertEqual(decoded.people[1].title, "Engineering manager")
        XCTAssertNil(decoded.people[1].reportsTo)
        XCTAssertEqual(decoded.people[1].descriptionRevision, 4)
        XCTAssertEqual(decoded.people[2].role, .owner)

        let reencoded = try CompanyPeopleRolesWire.encode(decoded)
        let roundTripped = try CompanyPeopleRolesWire.decodePlatform(
            CompanyPeopleRolesResponse.self,
            from: reencoded
        )
        XCTAssertEqual(roundTripped, decoded)
    }

    func testRejectsUnknownLeakedAndMalformedFieldsAcrossAllObjects() throws {
        // Leaked principalId inside person entry.
        let leakedPrincipal = """
        {
          "schemaVersion": 1,
          "companyId": "\(Self.companyID.rawValue)",
          "viewer": { "memberRef": "\(Self.memberRefA)", "role": "member" },
          "snapshotDigest": "\(Self.snapshotDigest)",
          "people": [{
            "memberRef": "\(Self.memberRefA)",
            "role": "member",
            "channelLeadOf": [],
            "title": null,
            "reportsTo": null,
            "descriptionRevision": 0,
            "principalId": "\(Self.companyID.rawValue)"
          }]
        }
        """
        XCTAssertThrowsError(
            try CompanyPeopleRolesWire.decodePlatform(CompanyPeopleRolesResponse.self, from: Data(leakedPrincipal.utf8))
        )

        // Leaked handle inside viewer.
        let leakedViewerField = """
        {
          "schemaVersion": 1,
          "companyId": "\(Self.companyID.rawValue)",
          "viewer": { "memberRef": "\(Self.memberRefA)", "role": "owner", "handle": "alice" },
          "snapshotDigest": "\(Self.snapshotDigest)",
          "people": []
        }
        """
        XCTAssertThrowsError(
            try CompanyPeopleRolesWire.decodePlatform(CompanyPeopleRolesResponse.self, from: Data(leakedViewerField.utf8))
        )

        // Unknown top-level key.
        let unknownTopLevel = """
        {
          "schemaVersion": 1,
          "companyId": "\(Self.companyID.rawValue)",
          "viewer": { "memberRef": "\(Self.memberRefA)", "role": "owner" },
          "snapshotDigest": "\(Self.snapshotDigest)",
          "people": [],
          "extra": true
        }
        """
        XCTAssertThrowsError(
            try CompanyPeopleRolesWire.decodePlatform(CompanyPeopleRolesResponse.self, from: Data(unknownTopLevel.utf8))
        )

        // Unknown key inside channelLeadOf entry.
        let unknownChannelLeadKey = """
        {
          "channelId": "\(Self.channelID.rawValue)",
          "revision": 1,
          "extra": "nope"
        }
        """
        XCTAssertThrowsError(
            try CompanyPeopleRolesWire.decodePlatform(CompanyChannelLeadEntry.self, from: Data(unknownChannelLeadKey.utf8))
        )

        // channelLeadOf revision must be >= 1.
        let zeroChannelRevision = """
        { "channelId": "\(Self.channelID.rawValue)", "revision": 0 }
        """
        XCTAssertThrowsError(
            try CompanyPeopleRolesWire.decodePlatform(CompanyChannelLeadEntry.self, from: Data(zeroChannelRevision.utf8))
        )

        // Wrong schemaVersion (2 and float 1.0).
        for badVersion in ["2", "0", "1.0", "true"] {
            let bad = """
            {
              "schemaVersion": \(badVersion),
              "companyId": "\(Self.companyID.rawValue)",
              "viewer": { "memberRef": "\(Self.memberRefA)", "role": "member" },
              "snapshotDigest": "\(Self.snapshotDigest)",
              "people": []
            }
            """
            XCTAssertThrowsError(
                try CompanyPeopleRolesWire.decodePlatform(CompanyPeopleRolesResponse.self, from: Data(bad.utf8)),
                "Expected bad schemaVersion \(badVersion) to fail"
            )
        }

        // Malformed snapshotDigest (not 64 lowercase hex chars).
        for badDigest in ["not-a-sha256", String(repeating: "AB", count: 32), String(repeating: "a", count: 63)] {
            let bad = """
            {
              "schemaVersion": 1,
              "companyId": "\(Self.companyID.rawValue)",
              "viewer": { "memberRef": "\(Self.memberRefA)", "role": "member" },
              "snapshotDigest": "\(badDigest)",
              "people": []
            }
            """
            XCTAssertThrowsError(
                try CompanyPeopleRolesWire.decodePlatform(CompanyPeopleRolesResponse.self, from: Data(bad.utf8))
            )
        }

        // Short / invalid viewer memberRef.
        let shortViewerRef = """
        {
          "schemaVersion": 1,
          "companyId": "\(Self.companyID.rawValue)",
          "viewer": { "memberRef": "short", "role": "owner" },
          "snapshotDigest": "\(Self.snapshotDigest)",
          "people": []
        }
        """
        XCTAssertThrowsError(
            try CompanyPeopleRolesWire.decodePlatform(CompanyPeopleRolesResponse.self, from: Data(shortViewerRef.utf8))
        )

        // Duplicate memberRef in people list.
        let duplicateMember = """
        {
          "schemaVersion": 1,
          "companyId": "\(Self.companyID.rawValue)",
          "viewer": { "memberRef": "\(Self.memberRefA)", "role": "member" },
          "snapshotDigest": "\(Self.snapshotDigest)",
          "people": [
            {
              "memberRef": "\(Self.memberRefA)",
              "role": "member",
              "channelLeadOf": [],
              "title": null,
              "reportsTo": null,
              "descriptionRevision": 0
            },
            {
              "memberRef": "\(Self.memberRefA)",
              "role": "admin",
              "channelLeadOf": [],
              "title": "Dup",
              "reportsTo": null,
              "descriptionRevision": 1
            }
          ]
        }
        """
        XCTAssertThrowsError(
            try CompanyPeopleRolesWire.decodePlatform(CompanyPeopleRolesResponse.self, from: Data(duplicateMember.utf8))
        )

        // Unknown field on CompanyMemberDescriptionPatchResponse & CompanyMemberDescription.
        let unknownPatchResponse = """
        {
          "schemaVersion": 1,
          "companyId": "\(Self.companyID.rawValue)",
          "description": {
            "memberRef": "\(Self.memberRefA)",
            "title": "Lead",
            "reportsTo": null,
            "descriptionRevision": 1,
            "role": "owner"
          }
        }
        """
        XCTAssertThrowsError(
            try CompanyPeopleRolesWire.decodePlatform(
                CompanyMemberDescriptionPatchResponse.self,
                from: Data(unknownPatchResponse.utf8)
            )
        )
    }

    // MARK: - 2. Canonical Title Validator & Sanitizer Edge Cases

    func testCanonicalTitleValidatorAndSanitizerParity() throws {
        // Valid canonical titles including Vietnamese NFC and exact 160-scalar emoji boundary.
        XCTAssertTrue(CompanyPeopleRolesText.isCanonicalTitle("Tr\u{01B0}\u{1EDF}ng nh\u{00F3}m K\u{1EF9} thu\u{1EAD}t"))
        XCTAssertTrue(CompanyPeopleRolesText.isCanonicalTitle(String(repeating: "\u{1F600}", count: 160)))
        XCTAssertFalse(CompanyPeopleRolesText.isCanonicalTitle(String(repeating: "\u{1F600}", count: 161)))
        XCTAssertTrue(CompanyPeopleRolesText.isCanonicalTitle("Staff Engineer"))
        XCTAssertTrue(CompanyPeopleRolesText.isCanonicalTitle("Lead \u{1F600}"))

        // Invalid canonical wire forms.
        XCTAssertFalse(CompanyPeopleRolesText.isCanonicalTitle(""))
        XCTAssertFalse(CompanyPeopleRolesText.isCanonicalTitle("   "))
        XCTAssertFalse(CompanyPeopleRolesText.isCanonicalTitle(" Lead "))
        XCTAssertFalse(CompanyPeopleRolesText.isCanonicalTitle("Lead  Manager"))
        XCTAssertFalse(CompanyPeopleRolesText.isCanonicalTitle("Bi\u{0300}nh Lead")) // NFD
        XCTAssertFalse(CompanyPeopleRolesText.isCanonicalTitle("Lead\nManager"))
        XCTAssertFalse(CompanyPeopleRolesText.isCanonicalTitle("Lead\rManager"))
        XCTAssertFalse(CompanyPeopleRolesText.isCanonicalTitle("Lead\tManager"))
        XCTAssertFalse(CompanyPeopleRolesText.isCanonicalTitle("Lead\u{202E}Manager")) // RLO bidi
        XCTAssertFalse(CompanyPeopleRolesText.isCanonicalTitle("Lead\u{2066}Manager")) // LRI bidi
        XCTAssertFalse(CompanyPeopleRolesText.isCanonicalTitle("Lead\u{2028}Manager")) // Line separator
        XCTAssertFalse(CompanyPeopleRolesText.isCanonicalTitle("Lead\u{0085}Manager")) // C1 NEL
        XCTAssertFalse(CompanyPeopleRolesText.isCanonicalTitle("Lead\u{00A0}Manager")) // NBSP
        XCTAssertFalse(CompanyPeopleRolesText.isCanonicalTitle("Lead\u{3000}Manager")) // Ideographic space

        // Sanitizer normalizes NFD, collapses horizontal spaces (including NBSP / ideographic space), and trims.
        XCTAssertEqual(
            try CompanyPeopleRolesText.sanitizeTitle("  Bi\u{0300}nh   Lead\u{00A0}Team\u{3000}One  "),
            "B\u{00EC}nh Lead Team One"
        )
        XCTAssertEqual(
            try CompanyPeopleRolesText.sanitizeTitle(String(repeating: "\u{1F600}", count: 160)),
            String(repeating: "\u{1F600}", count: 160)
        )

        // Blank / horizontal-whitespace-only clears cleanly (`nil`).
        XCTAssertNil(try CompanyPeopleRolesText.sanitizeTitle(""))
        XCTAssertNil(try CompanyPeopleRolesText.sanitizeTitle("   "))
        XCTAssertNil(try CompanyPeopleRolesText.sanitizeTitle(" \u{00A0}\u{3000} "))

        // Disallowed characters throw `.disallowedCharacters` (never silently clear).
        for disallowed in ["Lead\nBreak", "Lead\tTab", "Lead\u{202E}Bidi", "Lead\u{0085}Nel", "Lead\u{2028}Sep", "\n"] {
            XCTAssertThrowsError(try CompanyPeopleRolesText.sanitizeTitle(disallowed)) { error in
                XCTAssertEqual(error as? CompanyPeopleRolesTextError, .disallowedCharacters)
            }
        }

        // Over 160 Unicode scalar values throws `.tooLong(maxScalars: 160)`.
        XCTAssertThrowsError(
            try CompanyPeopleRolesText.sanitizeTitle(String(repeating: "\u{1F600}", count: 161))
        ) { error in
            XCTAssertEqual(error as? CompanyPeopleRolesTextError, .tooLong(maxScalars: 160))
        }
    }

    // MARK: - 3. Tri-State PATCH Encoding, 409 Conflict & Typed Error Envelopes

    func testPatchRequestTriStateEncodingAndValidation() throws {
        // Both fields set.
        let setBoth = try CompanyMemberDescriptionPatchRequest(
            expectedRevision: 0,
            title: .set("Staff Engineer"),
            reportsTo: .set(Self.memberRefB)
        )
        let setBothJSON = try JSONSerialization.jsonObject(
            with: try CompanyPeopleRolesWire.encode(setBoth)
        ) as? [String: Any]
        XCTAssertEqual(setBothJSON?["schemaVersion"] as? Int, 1)
        XCTAssertEqual(setBothJSON?["expectedRevision"] as? Int, 0)
        XCTAssertEqual(setBothJSON?["title"] as? String, "Staff Engineer")
        XCTAssertEqual(setBothJSON?["reportsTo"] as? String, Self.memberRefB)

        // Title set, reportsTo omitted (.unchanged): `reportsTo` key MUST be absent.
        let titleOnly = try CompanyMemberDescriptionPatchRequest(
            expectedRevision: 2,
            title: .set("Staff Engineer"),
            reportsTo: .unchanged
        )
        let titleOnlyData = try CompanyPeopleRolesWire.encode(titleOnly)
        let titleOnlyObj = try JSONSerialization.jsonObject(with: titleOnlyData) as? [String: Any]
        XCTAssertEqual(titleOnlyObj?["title"] as? String, "Staff Engineer")
        XCTAssertNil(titleOnlyObj?["reportsTo"])
        XCTAssertFalse(titleOnlyObj?.keys.contains("reportsTo") ?? true)

        // Explicit clear emits JSON `null` while leaving the other field omitted.
        let clearTitleOnly = try CompanyMemberDescriptionPatchRequest(
            expectedRevision: 3,
            title: .clear,
            reportsTo: .unchanged
        )
        let clearTitleData = try CompanyPeopleRolesWire.encode(clearTitleOnly)
        let clearTitleObj = try JSONSerialization.jsonObject(with: clearTitleData) as? [String: Any]
        XCTAssertTrue(clearTitleObj?.keys.contains("title") ?? false)
        XCTAssertTrue(clearTitleObj?["title"] is NSNull)
        XCTAssertFalse(clearTitleObj?.keys.contains("reportsTo") ?? true)

        let decodedClear = try CompanyPeopleRolesWire.decodeClient(
            CompanyMemberDescriptionPatchRequest.self,
            from: clearTitleData
        )
        XCTAssertEqual(decodedClear, clearTitleOnly)

        // Clear both fields.
        let clearBoth = try CompanyMemberDescriptionPatchRequest(
            expectedRevision: 3,
            title: .clear,
            reportsTo: .clear
        )
        let clearBothData = try CompanyPeopleRolesWire.encode(clearBoth)
        let clearBothObj = try JSONSerialization.jsonObject(with: clearBothData) as? [String: Any]
        XCTAssertTrue(clearBothObj?["title"] is NSNull)
        XCTAssertTrue(clearBothObj?["reportsTo"] is NSNull)

        // Strictly reject no-field patch on both Swift init and JSON decode.
        XCTAssertThrowsError(
            try CompanyMemberDescriptionPatchRequest(expectedRevision: 0, title: .unchanged, reportsTo: .unchanged)
        )
        XCTAssertThrowsError(
            try CompanyPeopleRolesWire.decodeClient(
                CompanyMemberDescriptionPatchRequest.self,
                from: Data(#"{"schemaVersion":1,"expectedRevision":0}"#.utf8)
            )
        )

        // Reject unknown keys (`role: "owner"`), negative revision, non-canonical title, invalid reportsTo.
        XCTAssertThrowsError(
            try CompanyPeopleRolesWire.decodeClient(
                CompanyMemberDescriptionPatchRequest.self,
                from: Data(#"{"schemaVersion":1,"expectedRevision":0,"title":"Lead","role":"owner"}"#.utf8)
            )
        )
        XCTAssertThrowsError(
            try CompanyMemberDescriptionPatchRequest(expectedRevision: -1, title: .set("Lead"))
        )
        XCTAssertThrowsError(
            try CompanyMemberDescriptionPatchRequest(expectedRevision: 0, title: .set(" Lead "))
        )
        XCTAssertThrowsError(
            try CompanyMemberDescriptionPatchRequest(expectedRevision: 0, reportsTo: .set("short"))
        )
    }

    func testConflictAndTypedErrorEnvelopeDecoding() throws {
        let conflictBody = Data("""
        {
          "schemaVersion": 1,
          "error": "conflict",
          "scope": "description",
          "current": {
            "memberRef": "\(Self.memberRefA)",
            "title": "Staff Engineer",
            "reportsTo": "\(Self.memberRefB)",
            "descriptionRevision": 2
          }
        }
        """.utf8)
        let decodedConflict = try CompanyPeopleRolesWireError.decode(status: 409, headers: [:], body: conflictBody)
        guard case let .conflict(conflict) = decodedConflict else {
            return XCTFail("Expected .conflict, got \(decodedConflict)")
        }
        XCTAssertEqual(conflict.scope, .description)
        XCTAssertEqual(conflict.current.memberRef, Self.memberRefA)
        XCTAssertEqual(conflict.current.title, "Staff Engineer")
        XCTAssertEqual(conflict.current.reportsTo, Self.memberRefB)
        XCTAssertEqual(conflict.current.descriptionRevision, 2)

        // Wrong scope ("book") and bare 409 are strictly rejected.
        let wrongScopeBody = Data("""
        {
          "schemaVersion": 1,
          "error": "conflict",
          "scope": "book",
          "current": {
            "memberRef": "\(Self.memberRefA)",
            "title": null,
            "reportsTo": null,
            "descriptionRevision": 2
          }
        }
        """.utf8)
        XCTAssertThrowsError(try CompanyPeopleRolesWireError.decode(status: 409, headers: [:], body: wrongScopeBody))
        XCTAssertThrowsError(
            try CompanyPeopleRolesWireError.decode(
                status: 409,
                headers: [:],
                body: Data(#"{"schemaVersion":1,"error":"conflict"}"#.utf8)
            )
        )

        // All typed error codes with exact HTTP statuses.
        let cases: [(Int, String, [String: String], CompanyPeopleRolesWireError)] = [
            (400, "invalid", [:], .invalid),
            (401, "unauthenticated", [:], .unauthenticated),
            (403, "denied", [:], .denied),
            (404, "not_found", [:], .notFound),
            (413, "too_large", [:], .tooLarge),
            (429, "rate_limited", ["Retry-After": "42"], .rateLimited(retryAfterSeconds: 42)),
            (429, "rate_limited", [:], .rateLimited(retryAfterSeconds: nil)),
            (503, "unavailable", [:], .unavailable),
        ]
        for (status, code, headers, expected) in cases {
            let body = Data(#"{"schemaVersion":1,"error":"\#(code)"}"#.utf8)
            XCTAssertEqual(
                try CompanyPeopleRolesWireError.decode(status: status, headers: headers, body: body),
                expected
            )
        }

        // Status/code mismatch throws statusMismatch.
        XCTAssertThrowsError(
            try CompanyPeopleRolesWireError.decode(
                status: 500,
                headers: [:],
                body: Data(#"{"schemaVersion":1,"error":"unavailable"}"#.utf8)
            )
        ) { error in
            XCTAssertEqual(error as? ContractViolation, .statusMismatch)
        }
    }

    // MARK: - 4. NativeDomainClient URLProtocol Tests

    @MainActor
    func testClientGetAndPatchFixedRoutesHeadersAndBodies() async throws {
        var capturedRequests: [URLRequest] = []
        CompanyPeopleRolesURLProtocol.state.handler = { request in
            capturedRequests.append(request)
            if request.httpMethod == "GET" {
                return .init(status: 200, body: Self.samplePeopleRolesJSON())
            }
            return .init(status: 200, body: Self.samplePatchResponseJSON(
                companyID: Self.companyID,
                memberRef: Self.memberRefA,
                title: "Principal Engineer",
                reportsTo: nil,
                revision: 1
            ))
        }

        let client = NativeDomainClient(
            testAuthorization: { _ in "bearer-token-1" },
            protocolClasses: [CompanyPeopleRolesURLProtocol.self]
        )

        let list = try await client.companyPeopleRoles(companyID: Self.companyID)
        XCTAssertEqual(list.companyId, Self.companyID)
        XCTAssertEqual(list.people.count, 2)

        let patchRequest = try CompanyMemberDescriptionPatchRequest(
            expectedRevision: 0,
            title: .set("Principal Engineer"),
            reportsTo: .clear
        )
        let patched = try await client.updateCompanyMemberDescription(
            companyID: Self.companyID,
            memberRef: Self.memberRefA,
            patchRequest
        )
        XCTAssertEqual(patched.companyId, Self.companyID)
        XCTAssertEqual(patched.description.memberRef, Self.memberRefA)
        XCTAssertEqual(patched.description.title, "Principal Engineer")
        XCTAssertNil(patched.description.reportsTo)
        XCTAssertEqual(patched.description.descriptionRevision, 1)

        XCTAssertEqual(capturedRequests.count, 2)
        let getReq = capturedRequests[0]
        XCTAssertEqual(
            getReq.url?.absoluteString,
            "https://api.atumplatform.com/api/matrix/v1/companies/\(Self.companyID.rawValue)/people-roles"
        )
        XCTAssertEqual(getReq.httpMethod, "GET")
        XCTAssertEqual(getReq.value(forHTTPHeaderField: "Authorization"), "Bearer bearer-token-1")
        XCTAssertEqual(getReq.value(forHTTPHeaderField: "Accept"), "application/json")
        XCTAssertNil(getReq.value(forHTTPHeaderField: CompanyWire.headerName))
        Self.assertNoForbiddenHeaders(getReq)

        let patchReq = capturedRequests[1]
        XCTAssertEqual(
            patchReq.url?.absoluteString,
            "https://api.atumplatform.com/api/matrix/v1/companies/\(Self.companyID.rawValue)/people/\(Self.memberRefA)/description"
        )
        XCTAssertEqual(patchReq.httpMethod, "PATCH")
        XCTAssertEqual(patchReq.value(forHTTPHeaderField: "Authorization"), "Bearer bearer-token-1")
        XCTAssertEqual(patchReq.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertNil(patchReq.value(forHTTPHeaderField: CompanyWire.headerName))
        Self.assertNoForbiddenHeaders(patchReq)
    }

    @MainActor
    func testClientRejectsInvalidCompanyIdAndMemberRefBeforeNetwork() async throws {
        var requestCount = 0
        CompanyPeopleRolesURLProtocol.state.handler = { _ in
            requestCount += 1
            return .init(status: 200, body: Self.samplePeopleRolesJSON())
        }

        let client = NativeDomainClient(
            testAuthorization: { _ in "bearer-token-1" },
            protocolClasses: [CompanyPeopleRolesURLProtocol.self]
        )
        let patch = try CompanyMemberDescriptionPatchRequest(expectedRevision: 0, title: .set("Lead"))

        for badCompanyID in ["not-a-uuid", "../other", "11111111-1111-4111-8111-111111111111/extra", ""] {
            do {
                _ = try await client.companyPeopleRoles(companyID: badCompanyID)
                XCTFail("Expected invalidRequest for companyId '\(badCompanyID)'")
            } catch {
                XCTAssertEqual(error as? NativeDomainClientFailure, .invalidRequest)
            }

            do {
                _ = try await client.updateCompanyMemberDescription(
                    companyID: badCompanyID,
                    memberRef: Self.memberRefA,
                    patch
                )
                XCTFail("Expected invalidRequest for companyId '\(badCompanyID)'")
            } catch {
                XCTAssertEqual(error as? NativeDomainClientFailure, .invalidRequest)
            }
        }

        let traversalRef = "../" + String(repeating: "A", count: 40)
        for badMemberRef in ["short", traversalRef, String(repeating: "A", count: 42) + "/", String(repeating: "A", count: 44), ""] {
            do {
                _ = try await client.updateCompanyMemberDescription(
                    companyID: Self.companyID,
                    memberRef: badMemberRef,
                    patch
                )
                XCTFail("Expected invalidRequest for memberRef '\(badMemberRef)'")
            } catch {
                XCTAssertEqual(error as? NativeDomainClientFailure, .invalidRequest)
            }
        }

        XCTAssertEqual(requestCount, 0)
    }

    @MainActor
    func testClientRejectsResponseIDMismatchesAndOversizedBodies() async throws {
        let client = NativeDomainClient(
            testAuthorization: { _ in "bearer-token-1" },
            protocolClasses: [CompanyPeopleRolesURLProtocol.self]
        )
        let patch = try CompanyMemberDescriptionPatchRequest(expectedRevision: 0, title: .set("Lead"))

        // 1. GET returns another companyId.
        CompanyPeopleRolesURLProtocol.state.handler = { _ in
            .init(status: 200, body: Self.samplePeopleRolesJSON(companyID: Self.otherCompanyID))
        }
        do {
            _ = try await client.companyPeopleRoles(companyID: Self.companyID)
            XCTFail("Expected invalidResponse on companyId mismatch")
        } catch {
            XCTAssertEqual(error as? NativeDomainClientFailure, .invalidResponse)
        }

        // 2. PATCH returns another companyId.
        CompanyPeopleRolesURLProtocol.state.handler = { _ in
            .init(status: 200, body: Self.samplePatchResponseJSON(
                companyID: Self.otherCompanyID,
                memberRef: Self.memberRefA,
                title: "Lead",
                reportsTo: nil,
                revision: 1
            ))
        }
        do {
            _ = try await client.updateCompanyMemberDescription(companyID: Self.companyID, memberRef: Self.memberRefA, patch)
            XCTFail("Expected invalidResponse on PATCH companyId mismatch")
        } catch {
            XCTAssertEqual(error as? NativeDomainClientFailure, .invalidResponse)
        }

        // 3. PATCH returns another memberRef.
        CompanyPeopleRolesURLProtocol.state.handler = { _ in
            .init(status: 200, body: Self.samplePatchResponseJSON(
                companyID: Self.companyID,
                memberRef: Self.memberRefB,
                title: "Lead",
                reportsTo: nil,
                revision: 1
            ))
        }
        do {
            _ = try await client.updateCompanyMemberDescription(companyID: Self.companyID, memberRef: Self.memberRefA, patch)
            XCTFail("Expected invalidResponse on PATCH memberRef mismatch")
        } catch {
            XCTAssertEqual(error as? NativeDomainClientFailure, .invalidResponse)
        }

        // 4. 409 conflict with mismatched current.memberRef rejected.
        CompanyPeopleRolesURLProtocol.state.handler = { _ in
            .init(status: 409, body: Self.sampleConflictJSON(memberRef: Self.memberRefB, title: "Other", revision: 3))
        }
        do {
            _ = try await client.updateCompanyMemberDescription(companyID: Self.companyID, memberRef: Self.memberRefA, patch)
            XCTFail("Expected invalidResponse on 409 memberRef mismatch")
        } catch {
            XCTAssertEqual(error as? NativeDomainClientFailure, .invalidResponse)
        }

        // 5. Oversized response rejected with responseTooLarge.
        let oversized = Data(repeating: 0x20, count: CompanyPeopleRolesContract.maximumResponseBodyBytes + 64)
        CompanyPeopleRolesURLProtocol.state.handler = { _ in
            .init(status: 200, body: oversized)
        }
        do {
            _ = try await client.companyPeopleRoles(companyID: Self.companyID)
            XCTFail("Expected responseTooLarge")
        } catch {
            XCTAssertEqual(error as? NativeDomainClientFailure, .responseTooLarge)
        }
    }

    @MainActor
    func testClientMapsTypedHTTPErrorsAndRefreshesBearerOn401() async throws {
        let client = NativeDomainClient(
            testAuthorization: { _ in "bearer-token-1" },
            protocolClasses: [CompanyPeopleRolesURLProtocol.self]
        )
        let patch = try CompanyMemberDescriptionPatchRequest(expectedRevision: 0, title: .set("Lead"))

        // 404 not_found
        CompanyPeopleRolesURLProtocol.state.handler = { _ in
            .init(status: 404, body: Data(#"{"schemaVersion":1,"error":"not_found"}"#.utf8))
        }
        do {
            _ = try await client.companyPeopleRoles(companyID: Self.companyID)
            XCTFail("Expected .notFound")
        } catch {
            XCTAssertEqual(error as? CompanyPeopleRolesWireError, .notFound)
        }

        // 403 denied
        CompanyPeopleRolesURLProtocol.state.handler = { _ in
            .init(status: 403, body: Data(#"{"schemaVersion":1,"error":"denied"}"#.utf8))
        }
        do {
            _ = try await client.updateCompanyMemberDescription(companyID: Self.companyID, memberRef: Self.memberRefA, patch)
            XCTFail("Expected .denied")
        } catch {
            XCTAssertEqual(error as? CompanyPeopleRolesWireError, .denied)
        }

        // 409 conflict
        CompanyPeopleRolesURLProtocol.state.handler = { _ in
            .init(status: 409, body: Self.sampleConflictJSON(memberRef: Self.memberRefA, title: "Updated", revision: 5))
        }
        do {
            _ = try await client.updateCompanyMemberDescription(companyID: Self.companyID, memberRef: Self.memberRefA, patch)
            XCTFail("Expected .conflict")
        } catch let CompanyPeopleRolesWireError.conflict(conflict) {
            XCTAssertEqual(conflict.current.memberRef, Self.memberRefA)
            XCTAssertEqual(conflict.current.title, "Updated")
            XCTAssertEqual(conflict.current.descriptionRevision, 5)
        }

        // 503 unavailable
        CompanyPeopleRolesURLProtocol.state.handler = { _ in
            .init(status: 503, body: Data(#"{"schemaVersion":1,"error":"unavailable"}"#.utf8))
        }
        do {
            _ = try await client.companyPeopleRoles(companyID: Self.companyID)
            XCTFail("Expected .unavailable")
        } catch {
            XCTAssertEqual(error as? CompanyPeopleRolesWireError, .unavailable)
        }

        // 401 single-flight bearer refresh -> retry succeeds with refreshed token.
        var authCalls: [Bool] = []
        var sentAuthHeaders: [String] = []
        let refreshingClient = NativeDomainClient(
            testAuthorization: { forceRefresh in
                authCalls.append(forceRefresh)
                return forceRefresh ? "fresh-token" : "stale-token"
            },
            protocolClasses: [CompanyPeopleRolesURLProtocol.self]
        )
        CompanyPeopleRolesURLProtocol.state.handler = { request in
            let header = request.value(forHTTPHeaderField: "Authorization") ?? ""
            sentAuthHeaders.append(header)
            if header == "Bearer stale-token" {
                return .init(status: 401, body: Data(#"{"schemaVersion":1,"error":"unauthenticated"}"#.utf8))
            }
            return .init(status: 200, body: Self.samplePeopleRolesJSON())
        }
        let refreshedResult = try await refreshingClient.companyPeopleRoles(companyID: Self.companyID)
        XCTAssertEqual(refreshedResult.companyId, Self.companyID)
        XCTAssertEqual(authCalls, [false, true])
        XCTAssertEqual(sentAuthHeaders, ["Bearer stale-token", "Bearer fresh-token"])

        // Terminal 401 after refresh invokes authenticationFailureObserver and throws .unauthenticated.
        var terminalReports = 0
        let terminalClient = NativeDomainClient(
            testAuthorization: { forceRefresh in forceRefresh ? "still-bad" : "old-bad" },
            protocolClasses: [CompanyPeopleRolesURLProtocol.self],
            onAuthenticationFailure: { _ in terminalReports += 1 }
        )
        CompanyPeopleRolesURLProtocol.state.handler = { _ in
            .init(status: 401, body: Data(#"{"schemaVersion":1,"error":"unauthenticated"}"#.utf8))
        }
        do {
            _ = try await terminalClient.companyPeopleRoles(companyID: Self.companyID)
            XCTFail("Expected .unauthenticated")
        } catch {
            XCTAssertEqual(error as? CompanyPeopleRolesWireError, .unauthenticated)
        }
        XCTAssertEqual(terminalReports, 1)
    }

    // MARK: - 5. CompanyPeopleRolesStore Tests

    @MainActor
    func testStoreAccountSwitchSignOutAndCompanySwitchGenerationFencing() async throws {
        let api = MockCompanyPeopleRolesAPI()
        let store = CompanyPeopleRolesStore()
        store.bind(owner: "@alice:chat.example", api: api)
        store.selectCompany(Self.companyID)

        var releaseCompanyARead: CheckedContinuation<CompanyPeopleRolesResponse, any Error>?
        api.onRead = { _ in
            try await withCheckedThrowingContinuation { releaseCompanyARead = $0 }
        }

        let staleCompanyTask = Task { await store.refresh() }
        while releaseCompanyARead == nil { await Task.yield() }
        XCTAssertEqual(store.state, .loading)

        // Switching to company B immediately wipes state and fences company A's late response.
        store.selectCompany(Self.otherCompanyID)
        XCTAssertEqual(store.activeCompanyID, Self.otherCompanyID)
        XCTAssertEqual(store.state, .idle)
        XCTAssertFalse(store.hasConfirmedAvailability)
        XCTAssertFalse(store.hasCompleteSnapshot)
        XCTAssertTrue(store.people.isEmpty)

        let companyASnapshot = try Self.makeResponse(companyID: Self.companyID, viewerRole: .owner)
        releaseCompanyARead?.resume(returning: companyASnapshot)
        await staleCompanyTask.value

        // Company A's late response must be completely discarded.
        XCTAssertEqual(store.activeCompanyID, Self.otherCompanyID)
        XCTAssertEqual(store.state, .idle)
        XCTAssertFalse(store.hasConfirmedAvailability)
        XCTAssertTrue(store.people.isEmpty)

        // Load company B cleanly, then test A -> signOut -> A fencing against late PATCH.
        let companyBSnapshot = try Self.makeResponse(
            companyID: Self.otherCompanyID,
            viewerRole: .admin,
            digest: Self.otherSnapshotDigest
        )
        api.onRead = { _ in companyBSnapshot }
        await store.refresh()
        XCTAssertTrue(store.hasCompleteSnapshot)
        XCTAssertTrue(store.hasConfirmedAvailability)
        XCTAssertTrue(store.viewerCanEditDescriptions)
        XCTAssertEqual(store.people.count, 2)

        var releaseLatePatch: CheckedContinuation<CompanyMemberDescriptionPatchResponse, any Error>?
        api.onPatch = { _, _, _ in
            try await withCheckedThrowingContinuation { releaseLatePatch = $0 }
        }
        let patchTask = Task { () -> Result<CompanyMemberDescription, any Error> in
            do {
                let updated = try await store.updateDescription(
                    memberRef: Self.memberRefA,
                    title: .set("Stale Patch")
                )
                return .success(updated)
            } catch {
                return .failure(error)
            }
        }
        while releaseLatePatch == nil { await Task.yield() }

        // Sign out and sign back in as the same owner & company: generation must fence the late PATCH.
        store.signOut()
        XCTAssertNil(store.owner)
        XCTAssertNil(store.activeCompanyID)
        XCTAssertTrue(store.people.isEmpty)
        XCTAssertFalse(store.hasConfirmedAvailability)
        XCTAssertFalse(store.viewerCanEditDescriptions)

        store.bind(owner: "@alice:chat.example", api: api)
        store.selectCompany(Self.otherCompanyID)
        let patchResponse = CompanyMemberDescriptionPatchResponse(
            companyId: Self.otherCompanyID,
            description: try CompanyMemberDescription(
                memberRef: Self.memberRefA,
                title: "Stale Patch",
                reportsTo: nil,
                descriptionRevision: 9
            )
        )
        releaseLatePatch?.resume(returning: patchResponse)
        let patchResult = await patchTask.value
        if case let .failure(error) = patchResult {
            XCTAssertEqual(error as? CompanyPeopleRolesFailure, .cancelled)
        } else {
            XCTFail("Expected late PATCH after sign-out to fail with .cancelled")
        }
        XCTAssertEqual(store.state, .idle)
        XCTAssertFalse(store.hasConfirmedAvailability)
        XCTAssertNil(store.descriptionRevision(for: Self.memberRefA))

        // Account switch (Alice -> Bob) wipes cached company & availability.
        await store.refresh()
        XCTAssertTrue(store.hasCompleteSnapshot)
        store.bind(owner: "@bob:chat.example", api: api)
        XCTAssertEqual(store.owner, "@bob:chat.example")
        XCTAssertNil(store.activeCompanyID)
        XCTAssertTrue(store.people.isEmpty)
        XCTAssertFalse(store.hasCompleteSnapshot)
        XCTAssertFalse(store.hasConfirmedAvailability)
        XCTAssertFalse(store.viewerCanEditDescriptions)
    }

    @MainActor
    func testStoreAvailabilityConfirmationRules() async throws {
        let api = MockCompanyPeopleRolesAPI()
        let store = CompanyPeopleRolesStore()
        store.bind(owner: "@alice:chat.example", api: api)
        store.selectCompany(Self.companyID)

        // NativeDomainClientFailure (authenticationRefused, transportUnavailable, cancelled, invalidResponse)
        // MUST NEVER confirm availability.
        let nonConfirmingErrors: [any Error] = [
            NativeDomainClientFailure.authenticationRefused,
            NativeDomainClientFailure.transportUnavailable,
            NativeDomainClientFailure.cancelled,
            NativeDomainClientFailure.invalidResponse,
        ]
        for error in nonConfirmingErrors {
            api.onRead = { _ in throw error }
            await store.refresh()
            XCTAssertFalse(
                store.hasConfirmedAvailability,
                "Expected \(error) NOT to confirm availability"
            )
        }

        // Decoded service wire errors (401 unauthenticated, 503 unavailable, 403 denied) DO confirm availability.
        let confirmingWireErrors: [CompanyPeopleRolesWireError] = [
            .unauthenticated,
            .unavailable,
            .denied,
            .rateLimited(retryAfterSeconds: 30),
        ]
        for wireError in confirmingWireErrors {
            store.selectCompany(nil)
            store.selectCompany(Self.companyID)
            XCTAssertFalse(store.hasConfirmedAvailability)
            api.onRead = { _ in throw wireError }
            await store.refresh()
            XCTAssertTrue(
                store.hasConfirmedAvailability,
                "Expected decoded \(wireError) to confirm availability"
            )
        }

        // 200 confirms availability, then 404 not_found clears it and enters .unavailable without error.
        api.onRead = { _ in try Self.makeResponse(companyID: Self.companyID, viewerRole: .owner) }
        await store.refresh()
        XCTAssertTrue(store.hasConfirmedAvailability)
        XCTAssertTrue(store.hasCompleteSnapshot)
        XCTAssertTrue(store.viewerCanEditDescriptions)

        api.onRead = { _ in throw CompanyPeopleRolesWireError.notFound }
        await store.refresh()
        XCTAssertEqual(store.state, .unavailable)
        XCTAssertFalse(store.hasConfirmedAvailability)
        XCTAssertFalse(store.hasCompleteSnapshot)
        XCTAssertFalse(store.viewerCanEditDescriptions)
        XCTAssertNil(store.lastError)
        XCTAssertTrue(store.people.isEmpty)
    }

    @MainActor
    func testStore503PreservesLoadedSnapshotAndMarksStale() async throws {
        let api = MockCompanyPeopleRolesAPI()
        let store = CompanyPeopleRolesStore()
        store.bind(owner: "@alice:chat.example", api: api)
        store.selectCompany(Self.companyID)

        let initial = try Self.makeResponse(companyID: Self.companyID, viewerRole: .admin)
        api.onRead = { _ in initial }
        await store.refresh()
        XCTAssertEqual(
            store.state,
            .loaded(companyId: Self.companyID,
                    viewer: initial.viewer,
                    snapshotDigest: initial.snapshotDigest,
                    people: initial.people)
        )
        XCTAssertFalse(store.isStale)
        XCTAssertNil(store.lastError)

        // Transient 503 preserves loaded snapshot, sets isStale = true and lastError = .unavailable.
        api.onRead = { _ in throw CompanyPeopleRolesWireError.unavailable }
        await store.refresh()
        XCTAssertEqual(
            store.state,
            .loaded(companyId: Self.companyID,
                    viewer: initial.viewer,
                    snapshotDigest: initial.snapshotDigest,
                    people: initial.people)
        )
        XCTAssertTrue(store.hasCompleteSnapshot)
        XCTAssertTrue(store.isStale)
        XCTAssertEqual(store.lastError, .unavailable)
        XCTAssertEqual(store.people, initial.people)
    }

    @MainActor
    func testStoreFirstLoadPartialFencePreservedOn503AndOlderGetRetryExitsLoading() async throws {
        let api = MockCompanyPeopleRolesAPI()
        let store = CompanyPeopleRolesStore()
        store.bind(owner: "@alice:chat.example", api: api)
        store.selectCompany(Self.companyID)

        // Single-member PATCH before first GET must NOT publish `.loaded`, but records revision fence.
        api.onPatch = { _, _, _ in
            CompanyMemberDescriptionPatchResponse(
                companyId: Self.companyID,
                description: try CompanyMemberDescription(
                    memberRef: Self.memberRefA,
                    title: "Fresh Title",
                    reportsTo: nil,
                    descriptionRevision: 5
                )
            )
        }
        _ = try await store.updateDescription(memberRef: Self.memberRefA, expectedRevision: 4, title: .set("Fresh Title"))
        XCTAssertFalse(store.hasCompleteSnapshot)
        XCTAssertEqual(store.state, .idle)
        XCTAssertTrue(store.hasConfirmedAvailability)
        XCTAssertTrue(store.isStale)
        XCTAssertEqual(store.descriptionRevision(for: Self.memberRefA), 5)

        // First-load 503 preserves the partial revision fence and exits `.loading` cleanly.
        api.onRead = { _ in throw CompanyPeopleRolesWireError.unavailable }
        await store.refresh()
        XCTAssertEqual(store.state, .failed(.unavailable))
        XCTAssertEqual(store.descriptionRevision(for: Self.memberRefA), 5)
        XCTAssertTrue(store.isStale)
        XCTAssertFalse(store.hasCompleteSnapshot)

        // Older GET retries once; if retry is still older, exits `.loading` cleanly without rewinding.
        var getCalls = 0
        api.onRead = { _ in
            getCalls += 1
            return try Self.makeResponse(companyID: Self.companyID, viewerRole: .admin, memberARevision: 4)
        }
        await store.refresh()
        XCTAssertEqual(getCalls, 2)
        XCTAssertEqual(store.state, .failed(.unavailable))
        XCTAssertEqual(store.descriptionRevision(for: Self.memberRefA), 5)
        XCTAssertFalse(store.hasCompleteSnapshot)
        XCTAssertTrue(store.isStale)

        // Once GET catches up (>= 5), full snapshot is adopted cleanly.
        api.onRead = { _ in
            try Self.makeResponse(
                companyID: Self.companyID,
                viewerRole: .admin,
                memberATitle: "Fresh Title",
                memberARevision: 5
            )
        }
        await store.refresh()
        XCTAssertTrue(store.hasCompleteSnapshot)
        XCTAssertFalse(store.isStale)
        XCTAssertEqual(store.person(memberRef: Self.memberRefA)?.title, "Fresh Title")
        XCTAssertEqual(store.person(memberRef: Self.memberRefA)?.descriptionRevision, 5)
    }

    @MainActor
    func testStoreMonotonicDescriptionRevisionAndConflictAdoption() async throws {
        let api = MockCompanyPeopleRolesAPI()
        let store = CompanyPeopleRolesStore()
        store.bind(owner: "@alice:chat.example", api: api)
        store.selectCompany(Self.companyID)

        api.onRead = { _ in
            try Self.makeResponse(
                companyID: Self.companyID,
                viewerRole: .owner,
                memberATitle: "Initial",
                memberARevision: 2
            )
        }
        await store.refresh()
        XCTAssertEqual(store.person(memberRef: Self.memberRefA)?.descriptionRevision, 2)
        XCTAssertEqual(store.person(memberRef: Self.memberRefA)?.role, .member)
        XCTAssertTrue(store.isChannelLead(memberRef: Self.memberRefB, channelId: Self.channelID))

        // 1. 409 conflict with newer current (revision 4) adopts current & re-throws conflict.
        let newerCurrent = try CompanyMemberDescription(
            memberRef: Self.memberRefA,
            title: "Server Winner",
            reportsTo: Self.memberRefB,
            descriptionRevision: 4
        )
        let conflict = CompanyMemberDescriptionConflict(current: newerCurrent)
        api.onPatch = { _, _, _ in throw CompanyPeopleRolesWireError.conflict(conflict) }
        do {
            _ = try await store.updateDescription(memberRef: Self.memberRefA, expectedRevision: 2, title: .set("Client Edit"))
            XCTFail("Expected .conflict")
        } catch let CompanyPeopleRolesFailure.conflict(received) {
            XCTAssertEqual(received, conflict)
        }
        XCTAssertEqual(store.person(memberRef: Self.memberRefA)?.title, "Server Winner")
        XCTAssertEqual(store.person(memberRef: Self.memberRefA)?.reportsTo, Self.memberRefB)
        XCTAssertEqual(store.person(memberRef: Self.memberRefA)?.descriptionRevision, 4)
        // Server-authorized membership role must NEVER be altered by description updates.
        XCTAssertEqual(store.person(memberRef: Self.memberRefA)?.role, .member)

        // 2. Late PATCH returning older revision (3 < 4) must NOT rewind.
        api.onPatch = { _, _, _ in
            CompanyMemberDescriptionPatchResponse(
                companyId: Self.companyID,
                description: try CompanyMemberDescription(
                    memberRef: Self.memberRefA,
                    title: "Rewound Title",
                    reportsTo: nil,
                    descriptionRevision: 3
                )
            )
        }
        _ = try await store.updateDescription(memberRef: Self.memberRefA, expectedRevision: 2, title: .set("Rewound Title"))
        XCTAssertEqual(store.person(memberRef: Self.memberRefA)?.title, "Server Winner")
        XCTAssertEqual(store.person(memberRef: Self.memberRefA)?.descriptionRevision, 4)

        // 3. Late 409 conflict with older revision (3 < 4) must NOT rewind.
        let olderConflict = CompanyMemberDescriptionConflict(
            current: try CompanyMemberDescription(
                memberRef: Self.memberRefA,
                title: "Older Conflict",
                reportsTo: nil,
                descriptionRevision: 3
            )
        )
        api.onPatch = { _, _, _ in throw CompanyPeopleRolesWireError.conflict(olderConflict) }
        do {
            _ = try await store.updateDescription(memberRef: Self.memberRefA, expectedRevision: 2, title: .set("Attempt"))
            XCTFail("Expected .conflict")
        } catch CompanyPeopleRolesFailure.conflict {
            // Expected.
        }
        XCTAssertEqual(store.person(memberRef: Self.memberRefA)?.title, "Server Winner")
        XCTAssertEqual(store.person(memberRef: Self.memberRefA)?.descriptionRevision, 4)

        // 4. 409 conflict with mismatched memberRef is rejected and mutates neither member A nor member B.
        let mismatchedConflict = CompanyMemberDescriptionConflict(
            current: try CompanyMemberDescription(
                memberRef: Self.memberRefB,
                title: "Hijacked",
                reportsTo: nil,
                descriptionRevision: 99
            )
        )
        api.onPatch = { _, _, _ in throw CompanyPeopleRolesWireError.conflict(mismatchedConflict) }
        do {
            _ = try await store.updateDescription(memberRef: Self.memberRefA, expectedRevision: 4, title: .set("Attempt"))
            XCTFail("Expected .invalidResponse on mismatched conflict memberRef")
        } catch {
            XCTAssertEqual(error as? CompanyPeopleRolesFailure, .invalidResponse)
        }
        XCTAssertEqual(store.person(memberRef: Self.memberRefA)?.title, "Server Winner")
        XCTAssertEqual(store.person(memberRef: Self.memberRefA)?.descriptionRevision, 4)
        XCTAssertEqual(store.person(memberRef: Self.memberRefB)?.title, "Engineering manager")
        XCTAssertEqual(store.person(memberRef: Self.memberRefB)?.descriptionRevision, 4)
    }

    @MainActor
    func testAccessChangeReplacesEarlierReadAndCannotFollowAClientSwitch() async throws {
        let api = MockCompanyPeopleRolesAPI()
        let store = CompanyPeopleRolesStore()
        store.bind(owner: "@alice:chat.example", api: api)
        store.selectCompany(Self.companyID)
        let before = try Self.makeResponse(companyID: Self.companyID, viewerRole: .owner)
        let after = try Self.makeResponse(companyID: Self.companyID, viewerRole: .admin)
        var pending: CheckedContinuation<CompanyPeopleRolesResponse, Never>?
        api.onRead = { _ in await withCheckedContinuation { pending = $0 } }
        let earlier = Task { await store.refresh() }
        while pending == nil { await Task.yield() }
        api.onRead = { _ in after }
        let confirmation = store.refreshAfterAccessChange()
        pending?.resume(returning: before)
        await earlier.value
        await confirmation.value
        XCTAssertEqual(store.viewer?.role, .admin)

        let replacement = MockCompanyPeopleRolesAPI()
        replacement.onRead = { _ in XCTFail("A queued read used the replacement client"); return before }
        let queued = store.refreshAfterAccessChange()
        store.setAPI(replacement)
        await queued.value
        XCTAssertEqual(store.viewer?.role, .admin)
    }

    @MainActor
    func testViewerCanEditDescriptionsByRoleAndState() async throws {
        let api = MockCompanyPeopleRolesAPI()
        let store = CompanyPeopleRolesStore()
        XCTAssertFalse(store.viewerCanEditDescriptions)

        store.bind(owner: "@alice:chat.example", api: api)
        store.selectCompany(Self.companyID)
        XCTAssertFalse(store.viewerCanEditDescriptions)

        // Owner -> true
        api.onRead = { _ in try Self.makeResponse(companyID: Self.companyID, viewerRole: .owner) }
        await store.refresh()
        XCTAssertTrue(store.viewerCanEditDescriptions)

        // Admin -> true
        api.onRead = { _ in try Self.makeResponse(companyID: Self.companyID, viewerRole: .admin) }
        await store.refresh()
        XCTAssertTrue(store.viewerCanEditDescriptions)

        // Member -> false
        api.onRead = { _ in try Self.makeResponse(companyID: Self.companyID, viewerRole: .member) }
        await store.refresh()
        XCTAssertFalse(store.viewerCanEditDescriptions)

        // Unavailable -> false
        api.onRead = { _ in throw CompanyPeopleRolesWireError.notFound }
        await store.refresh()
        XCTAssertEqual(store.state, .unavailable)
        XCTAssertFalse(store.viewerCanEditDescriptions)
    }

    @MainActor
    func testStorePatchScopeGateBlocksInitialAnd401RetryDispatchOnCompanySwitchAndSetAPI() async throws {
        // 1. Company switch while initial bearer lookup suspends must block HTTP dispatch completely.
        var initialAuthRequests = 0
        var resumeInitialAuth: CheckedContinuation<String, any Error>?
        var httpRequests = 0
        let client1 = NativeDomainClient(
            testAuthorization: { _ in
                initialAuthRequests += 1
                return try await withCheckedThrowingContinuation { resumeInitialAuth = $0 }
            },
            protocolClasses: [CompanyPeopleRolesURLProtocol.self]
        )
        CompanyPeopleRolesURLProtocol.state.handler = { _ in
            httpRequests += 1
            return .init(
                status: 200,
                body: Self.samplePatchResponseJSON(
                    companyID: Self.companyID,
                    memberRef: Self.memberRefA,
                    title: "Should Not Send",
                    reportsTo: nil,
                    revision: 1
                )
            )
        }

        let store = CompanyPeopleRolesStore()
        store.bind(owner: "@alice:chat.example", api: client1)
        store.selectCompany(Self.companyID)

        let blockedInitialTask = Task { () -> Result<CompanyMemberDescription, any Error> in
            do {
                let description = try await store.updateDescription(
                    memberRef: Self.memberRefA,
                    expectedRevision: 0,
                    title: .set("Should Not Send")
                )
                return .success(description)
            } catch {
                return .failure(error)
            }
        }
        while resumeInitialAuth == nil { await Task.yield() }
        XCTAssertEqual(initialAuthRequests, 1)

        // Switch company while bearer lookup is suspended.
        store.selectCompany(Self.otherCompanyID)
        resumeInitialAuth?.resume(returning: "bearer-after-switch")

        let initialOutcome = await blockedInitialTask.value
        if case let .failure(error) = initialOutcome {
            XCTAssertEqual(error as? CompanyPeopleRolesFailure, .cancelled)
        } else {
            XCTFail("Expected PATCH blocked on company switch to fail with .cancelled")
        }
        XCTAssertEqual(httpRequests, 0, "Retired PATCH must not dispatch an HTTP request after company switch")

        // 2. setAPI while 401 refresh bearer lookup suspends must block retry PATCH dispatch.
        var refreshContinuation: CheckedContinuation<String, any Error>?
        var retryHTTPRequests = 0
        let client2 = NativeDomainClient(
            testAuthorization: { forceRefresh in
                if !forceRefresh {
                    return "stale-bearer"
                }
                return try await withCheckedThrowingContinuation { refreshContinuation = $0 }
            },
            protocolClasses: [CompanyPeopleRolesURLProtocol.self]
        )
        let replacementAPI = MockCompanyPeopleRolesAPI()
        CompanyPeopleRolesURLProtocol.state.handler = { _ in
            retryHTTPRequests += 1
            return .init(status: 401, body: Data(#"{"schemaVersion":1,"error":"unauthenticated"}"#.utf8))
        }

        store.selectCompany(Self.companyID)
        store.setAPI(client2)

        let blockedRetryTask = Task { () -> Result<CompanyMemberDescription, any Error> in
            do {
                let description = try await store.updateDescription(
                    memberRef: Self.memberRefA,
                    expectedRevision: 0,
                    title: .set("Should Not Retry")
                )
                return .success(description)
            } catch {
                return .failure(error)
            }
        }
        while refreshContinuation == nil { await Task.yield() }
        XCTAssertEqual(retryHTTPRequests, 1)

        // Replace API transport while 401 bearer refresh is suspended.
        store.setAPI(replacementAPI)
        refreshContinuation?.resume(returning: "refreshed-bearer")

        let retryOutcome = await blockedRetryTask.value
        if case let .failure(error) = retryOutcome {
            XCTAssertEqual(error as? CompanyPeopleRolesFailure, .cancelled)
        } else {
            XCTFail("Expected PATCH retry blocked on setAPI to fail with .cancelled")
        }
        XCTAssertEqual(retryHTTPRequests, 1, "Retired 401 PATCH retry must not dispatch after setAPI")
    }

    @MainActor
    func testStoreGet403DeniedClearsLoadedRosterAndEditPermissionWhileConfirmingAvailability() async throws {
        let api = MockCompanyPeopleRolesAPI()
        let store = CompanyPeopleRolesStore()
        store.bind(owner: "@alice:chat.example", api: api)
        store.selectCompany(Self.companyID)

        let loaded = try Self.makeResponse(companyID: Self.companyID, viewerRole: .admin)
        api.onRead = { _ in loaded }
        await store.refresh()
        XCTAssertTrue(store.hasCompleteSnapshot)
        XCTAssertTrue(store.hasConfirmedAvailability)
        XCTAssertTrue(store.viewerCanEditDescriptions)
        XCTAssertEqual(store.people.count, 2)
        XCTAssertNotNil(store.descriptionRevision(for: Self.memberRefA))

        // Definitive GET 403 denied (viewer no longer has active membership):
        // must wipe cached roster, viewer role, and edit permission while keeping availability confirmed.
        api.onRead = { _ in throw CompanyPeopleRolesWireError.denied }
        await store.refresh()
        XCTAssertEqual(store.state, .failed(.denied))
        XCTAssertEqual(store.lastError, .denied)
        XCTAssertTrue(store.hasConfirmedAvailability)
        XCTAssertFalse(store.hasCompleteSnapshot)
        XCTAssertFalse(store.viewerCanEditDescriptions)
        XCTAssertNil(store.viewer)
        XCTAssertNil(store.snapshotDigest)
        XCTAssertTrue(store.people.isEmpty)
        XCTAssertNil(store.person(memberRef: Self.memberRefA))
        XCTAssertNil(store.descriptionRevision(for: Self.memberRefA))
        XCTAssertFalse(store.isStale)
    }

    @MainActor
    func testStoreSynchronousSetAPIDuringLoadingOnChangeDoesNotDisableFutureRefresh() async throws {
        let initialAPI = MockCompanyPeopleRolesAPI()
        let replacementAPI = MockCompanyPeopleRolesAPI()
        var initialReadCalls = 0
        var replacementReadCalls = 0
        initialAPI.onRead = { _ in
            initialReadCalls += 1
            return try Self.makeResponse(companyID: Self.companyID, viewerRole: .member)
        }
        replacementAPI.onRead = { _ in
            replacementReadCalls += 1
            return try Self.makeResponse(companyID: Self.companyID, viewerRole: .owner)
        }

        let store = CompanyPeopleRolesStore()
        store.bind(owner: "@alice:chat.example", api: initialAPI)
        store.selectCompany(Self.companyID)

        var swappedOnce = false
        store.onChange = { [weak store] state in
            if state == .loading, !swappedOnce {
                swappedOnce = true
                store?.setAPI(replacementAPI)
            }
        }

        await store.refresh()
        XCTAssertTrue(swappedOnce)
        XCTAssertEqual(initialReadCalls, 0, "Cancelled initial refresh task must not dispatch after synchronous setAPI")
        XCTAssertEqual(store.state, .idle)

        // Subsequent refresh must NOT join a stale completed task; it must read via replacementAPI.
        await store.refresh()
        XCTAssertEqual(replacementReadCalls, 1)
        XCTAssertTrue(store.hasCompleteSnapshot)
        XCTAssertTrue(store.viewerCanEditDescriptions)
        XCTAssertEqual(store.people.count, 2)
    }

    // MARK: - Helpers

    private static func makeResponse(
        companyID: NativeID,
        viewerRole: CompanyPersonRole,
        digest: String = snapshotDigest,
        memberATitle: String? = nil,
        memberARevision: Int = 0
    ) throws -> CompanyPeopleRolesResponse {
        try CompanyPeopleRolesResponse(
            companyId: companyID,
            viewer: CompanyPeopleRolesViewer(memberRef: memberRefA, role: viewerRole),
            snapshotDigest: digest,
            people: [
                CompanyPersonRoleEntry(
                    memberRef: memberRefA,
                    role: .member,
                    channelLeadOf: [],
                    title: memberATitle,
                    reportsTo: memberRefB,
                    descriptionRevision: memberARevision
                ),
                CompanyPersonRoleEntry(
                    memberRef: memberRefB,
                    role: .admin,
                    channelLeadOf: [CompanyChannelLeadEntry(channelId: channelID, revision: 2)],
                    title: "Engineering manager",
                    reportsTo: nil,
                    descriptionRevision: 4
                ),
            ]
        )
    }

    private static func samplePeopleRolesJSON(companyID: NativeID = companyID) -> Data {
        Data("""
        {
          "schemaVersion": 1,
          "companyId": "\(companyID.rawValue)",
          "viewer": { "memberRef": "\(memberRefA)", "role": "admin" },
          "snapshotDigest": "\(snapshotDigest)",
          "people": [
            {
              "memberRef": "\(memberRefA)",
              "role": "admin",
              "channelLeadOf": [],
              "title": null,
              "reportsTo": "\(memberRefB)",
              "descriptionRevision": 0
            },
            {
              "memberRef": "\(memberRefB)",
              "role": "owner",
              "channelLeadOf": [{ "channelId": "\(channelID.rawValue)", "revision": 2 }],
              "title": "Engineering manager",
              "reportsTo": null,
              "descriptionRevision": 4
            }
          ]
        }
        """.utf8)
    }

    private static func samplePatchResponseJSON(
        companyID: NativeID,
        memberRef: String,
        title: String?,
        reportsTo: String?,
        revision: Int
    ) -> Data {
        let titleJSON = title.map { "\"\($0)\"" } ?? "null"
        let reportsToJSON = reportsTo.map { "\"\($0)\"" } ?? "null"
        return Data("""
        {
          "schemaVersion": 1,
          "companyId": "\(companyID.rawValue)",
          "description": {
            "memberRef": "\(memberRef)",
            "title": \(titleJSON),
            "reportsTo": \(reportsToJSON),
            "descriptionRevision": \(revision)
          }
        }
        """.utf8)
    }

    private static func sampleConflictJSON(memberRef: String, title: String?, revision: Int) -> Data {
        let titleJSON = title.map { "\"\($0)\"" } ?? "null"
        return Data("""
        {
          "schemaVersion": 1,
          "error": "conflict",
          "scope": "description",
          "current": {
            "memberRef": "\(memberRef)",
            "title": \(titleJSON),
            "reportsTo": null,
            "descriptionRevision": \(revision)
          }
        }
        """.utf8)
    }

    private static func assertNoForbiddenHeaders(_ request: URLRequest, file: StaticString = #filePath, line: UInt = #line) {
        let forbidden = [
            "cookie",
            "origin",
            "x-atum-principal",
            "x-atum-controller",
            "x-atum-runtime-credential",
            "x-atum-executor",
        ]
        let lowercasedKeys = Set((request.allHTTPHeaderFields ?? [:]).keys.map { $0.lowercased() })
        for header in forbidden {
            XCTAssertFalse(lowercasedKeys.contains(header), "Forbidden header '\(header)' must not be sent", file: file, line: line)
        }
    }
}

// MARK: - Test Doubles

private final class CompanyPeopleRolesURLProtocol: URLProtocol {
    struct StubResponse: Sendable {
        let status: Int
        let headers: [String: String]
        let body: Data

        init(status: Int, headers: [String: String] = [:], body: Data) {
            self.status = status
            self.headers = headers
            self.body = body
        }
    }

    final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var _handler: ((URLRequest) throws -> StubResponse)?

        var handler: ((URLRequest) throws -> StubResponse)? {
            get { lock.withLock { _handler } }
            set { lock.withLock { _handler = newValue } }
        }

        func reset() {
            lock.withLock { _handler = nil }
        }
    }

    static let state = State()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.state.handler, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let stub = try handler(request)
            var headers = stub.headers
            if headers.keys.allSatisfy({ $0.caseInsensitiveCompare("Content-Type") != .orderedSame }) {
                headers["Content-Type"] = "application/json"
            }
            let response = HTTPURLResponse(url: url,
                                           statusCode: stub.status,
                                           httpVersion: "HTTP/1.1",
                                           headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: stub.body)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@MainActor
private final class MockCompanyPeopleRolesAPI: CompanyPeopleRolesAPI {
    var onRead: ((NativeID) async throws -> CompanyPeopleRolesResponse)?
    var onPatch: ((NativeID, String, CompanyMemberDescriptionPatchRequest) async throws -> CompanyMemberDescriptionPatchResponse)?

    func companyPeopleRoles(companyID: NativeID,
                            isCurrent: @escaping NativeDispatchGate) async throws -> CompanyPeopleRolesResponse {
        guard isCurrent() else { throw NativeDomainClientFailure.cancelled }
        guard let onRead else { throw CompanyPeopleRolesWireError.unavailable }
        return try await onRead(companyID)
    }

    func updateCompanyMemberDescription(companyID: NativeID,
                                        memberRef: String,
                                        _ request: CompanyMemberDescriptionPatchRequest,
                                        isCurrent: @escaping NativeDispatchGate) async throws
        -> CompanyMemberDescriptionPatchResponse {
        guard isCurrent() else { throw NativeDomainClientFailure.cancelled }
        guard let onPatch else { throw CompanyPeopleRolesWireError.unavailable }
        return try await onPatch(companyID, memberRef, request)
    }
}
