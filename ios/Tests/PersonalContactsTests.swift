import CryptoKit
import Foundation
import XCTest
@testable import AtumNativeAPI

@available(macOS 14.0, *)
final class PersonalContactsTests: XCTestCase {
    private static let expectedPinnedSHA256 = "7e2926a2e33c0f9f4690aa671921247fbd30032497bf66cd9daedb3bc3add4e5"

    override func tearDown() {
        PersonalContactsURLProtocol.state.reset()
        super.tearDown()
    }

    // MARK: - Pack Helpers

    private func packURL() throws -> URL {
        try XCTUnwrap(Bundle.module.url(forResource: "contacts-v1", withExtension: nil))
    }

    private func packData(_ relativePath: String) throws -> Data {
        try Data(contentsOf: packURL().appendingPathComponent(relativePath))
    }

    private func packJSONObject(_ relativePath: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: packData(relativePath)) as? [String: Any])
    }

    private func lengthPrefix<T: FixedWidthInteger>(_ value: T, bytes: Int) -> Data {
        var big = value.bigEndian
        return withUnsafeBytes(of: &big) { Data($0.suffix(bytes)) }
    }

    private func makeContact(id: String = "0b6f1a20-0000-4000-8000-000000000001",
                             matrixUser: String = "@binh:chat.example",
                             state: PersonalContactSubjectState = .active,
                             alias: String? = "Bình",
                             relationship: String? = "friend",
                             note: String? = "Met at the Hanoi meetup",
                             revision: Int = 1,
                             createdAt: String = "2026-12-13T02:00:00Z",
                             updatedAt: String = "2026-12-13T02:00:00Z") throws -> PersonalContact {
        try PersonalContact(contactId: NativeID(id),
                            subject: PersonalContactSubject(matrixUser: NativeMatrixUser(matrixUser), state: state),
                            alias: alias,
                            relationship: relationship,
                            note: note,
                            revision: revision,
                            createdAt: createdAt,
                            updatedAt: updatedAt)
    }

    // MARK: - 1. Frozen Pack Integrity (PINNED-SHA256)

    func testVendoredPackMatchesFrozenPinnedSHA256() throws {
        let pinned = String(decoding: try packData("PINNED-SHA256"), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(pinned, Self.expectedPinnedSHA256)

        let contract = try packJSONObject("contract.json")
        XCTAssertEqual(contract["contract_id"] as? String, "atum.contacts")
        XCTAssertEqual(contract["version"] as? Int, 1)
        XCTAssertEqual(contract["status"] as? String, "frozen")

        let packFiles = try XCTUnwrap(contract["pack_files"] as? [String])
        XCTAssertEqual(packFiles.count, 36, "Expected README.md + contract.json + 34 fixtures")

        var hash = SHA256()
        for file in packFiles {
            let name = Data(file.utf8)
            let body = try packData(file)
            hash.update(data: lengthPrefix(UInt32(name.count), bytes: 4))
            hash.update(data: name)
            hash.update(data: lengthPrefix(UInt64(body.count), bytes: 8))
            hash.update(data: body)
        }
        let computed = hash.finalize().map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(computed, Self.expectedPinnedSHA256)
    }

    // MARK: - 2. All 34 Golden Fixtures

    func testAll34GoldenFixturesMatchContractExpectationsAndRoundTrip() throws {
        let contract = try packJSONObject("contract.json")
        let fixtures = try XCTUnwrap(contract["fixtures"] as? [[String: Any]])
        XCTAssertEqual(fixtures.count, 34, "Contract pack must contain exactly 34 golden fixtures")

        var acceptedCount = 0
        var rejectedCount = 0

        for entry in fixtures {
            let file = try XCTUnwrap(entry["file"] as? String)
            let message = try XCTUnwrap(entry["message"] as? String)
            let expect = try XCTUnwrap(entry["expect"] as? String)
            let data = try packData(file)

            let parsed = try verifyFixture(message: message, data: data, shouldAccept: expect == "accept", file: file)
            XCTAssertEqual(parsed, expect == "accept", "\(file) (\(message)) must be \(expect)ed")
            if expect == "accept" {
                acceptedCount += 1
            } else {
                rejectedCount += 1
            }
        }

        XCTAssertEqual(acceptedCount, 18)
        XCTAssertEqual(rejectedCount, 16)
        XCTAssertEqual(acceptedCount + rejectedCount, 34)
    }

    private func verifyFixture(message: String, data: Data, shouldAccept: Bool, file: String) throws -> Bool {
        func checkPlatform<T: Codable & Equatable>(_ type: T.Type) -> Bool {
            guard let decoded = try? PersonalContactsWire.decodePlatform(type, from: data) else { return false }
            if shouldAccept {
                guard let reencoded = try? PersonalContactsWire.encode(decoded),
                      let roundTripped = try? PersonalContactsWire.decodePlatform(type, from: reencoded) else {
                    XCTFail("Round-trip failed for \(file)")
                    return false
                }
                XCTAssertEqual(roundTripped, decoded, "Round-trip mismatch for \(file)")
            }
            return true
        }

        func checkClient<T: Codable & Equatable>(_ type: T.Type) -> Bool {
            guard let decoded = try? PersonalContactsWire.decodeClient(type, from: data) else { return false }
            if shouldAccept {
                guard let reencoded = try? PersonalContactsWire.encode(decoded),
                      let roundTripped = try? PersonalContactsWire.decodeClient(type, from: reencoded) else {
                    XCTFail("Round-trip failed for \(file)")
                    return false
                }
                XCTAssertEqual(roundTripped, decoded, "Round-trip mismatch for \(file)")
            }
            return true
        }

        switch message {
        case "contacts.list.response":
            return checkPlatform(PersonalContactsListResponse.self)
        case "contacts.read.response":
            return checkPlatform(PersonalContactReadResponse.self)
        case "contacts.save.request":
            return checkClient(PersonalContactSaveRequest.self)
        case "contacts.save.response":
            return checkPlatform(PersonalContactSaveResponse.self)
        case "contacts.update.request":
            return checkClient(PersonalContactUpdateRequest.self)
        case "contacts.update.response":
            return checkPlatform(PersonalContactUpdateResponse.self)
        case "contacts.remove.request":
            return checkClient(PersonalContactRemoveRequest.self)
        case "contacts.remove.response":
            return checkPlatform(PersonalContactRemoveResponse.self)
        case "contacts.conflict.response":
            return checkPlatform(PersonalContactsConflict.self)
        case "contacts.limit_reached.response":
            return checkPlatform(PersonalContactsLimitReached.self)
        case "contacts.error.response":
            return checkPlatform(PersonalContactsErrorResponse.self)
        default:
            XCTFail("Unhandled message family \(message) for \(file)")
            return false
        }
    }

    func testAdditionalWireContractInvariants() throws {
        // scope == "contact" with current: null must be rejected.
        let contactNullConflict = Data("""
        {"schemaVersion":1,"error":"conflict","scope":"contact","current":null,"bookRevision":2}
        """.utf8)
        XCTAssertThrowsError(try PersonalContactsWire.decodePlatform(PersonalContactsConflict.self,
                                                                     from: contactNullConflict))

        // remove.response with removed: false must be rejected.
        let notRemoved = Data("""
        {"schemaVersion":1,"bookRevision":3,"contactId":"0b6f1a20-0000-4000-8000-000000000001","removed":false}
        """.utf8)
        XCTAssertThrowsError(try PersonalContactsWire.decodePlatform(PersonalContactRemoveResponse.self,
                                                                     from: notRemoved))

        // Fractional number in revision field must be rejected by WireInteger.
        let floatRevision = Data("""
        {"schemaVersion":1,"expectedRevision":1.5}
        """.utf8)
        XCTAssertThrowsError(try PersonalContactsWire.decodeClient(PersonalContactRemoveRequest.self,
                                                                   from: floatRevision))

        // Invalid timestamp (timezone offset instead of Z) must be rejected.
        let badTimestamp = Data("""
        {
          "schemaVersion":1,
          "bookRevision":1,
          "contact":{
            "contactId":"0b6f1a20-0000-4000-8000-000000000001",
            "subject":{"matrixUser":"@binh:chat.example","state":"active"},
            "alias":"Bình","relationship":null,"note":null,
            "revision":1,
            "createdAt":"2026-12-13T02:00:00+07:00",
            "updatedAt":"2026-12-13T02:00:00Z"
          }
        }
        """.utf8)
        XCTAssertThrowsError(try PersonalContactsWire.decodePlatform(PersonalContactReadResponse.self,
                                                                     from: badTimestamp))

        // Update request tri-state encoding: `.clear` writes explicit null, `.unchanged` omits key.
        let update = try PersonalContactUpdateRequest(expectedRevision: 4,
                                                      alias: .set("Bình Nguyễn"),
                                                      relationship: .unchanged,
                                                      note: .clear)
        let encoded = try PersonalContactsWire.encode(update)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(json["schemaVersion"] as? Int, 1)
        XCTAssertEqual(json["expectedRevision"] as? Int, 4)
        XCTAssertEqual(json["alias"] as? String, "Bình Nguyễn")
        XCTAssertNil(json["relationship"], "Unchanged field must be omitted from JSON")
        XCTAssertTrue(json.keys.contains("note"), "Cleared field must be present in JSON")
        XCTAssertTrue(json["note"] is NSNull, "Cleared field must serialize as explicit JSON null")

        // All unchanged must throw.
        XCTAssertThrowsError(try PersonalContactUpdateRequest(expectedRevision: 1))
    }

    // MARK: - 3. Canonical Text Validator & Client Sanitizer

    func testCanonicalValidatorAndClientSanitizerEdgeCases() throws {
        // 61 emojis pass (61 scalars <= 120, even though UTF-16 length is 122).
        let emoji61 = String(repeating: "😀", count: 61)
        XCTAssertTrue(PersonalContactText.isCanonicalAlias(emoji61))
        XCTAssertEqual(try PersonalContactText.sanitizeAlias(emoji61), emoji61)

        // 121 emojis rejected (121 scalars > 120).
        let emoji121 = String(repeating: "😀", count: 121)
        XCTAssertFalse(PersonalContactText.isCanonicalAlias(emoji121))
        XCTAssertThrowsError(try PersonalContactText.sanitizeAlias(emoji121)) { error in
            XCTAssertEqual(error as? PersonalContactTextError, .tooLong(maxScalars: 120))
        }

        // Relationship limit: 64 passes, 65 fails.
        let rel64 = String(repeating: "a", count: 64)
        let rel65 = String(repeating: "a", count: 65)
        XCTAssertTrue(PersonalContactText.isCanonicalRelationship(rel64))
        XCTAssertFalse(PersonalContactText.isCanonicalRelationship(rel65))
        XCTAssertEqual(try PersonalContactText.sanitizeRelationship("  " + rel64 + "  "), rel64)
        XCTAssertThrowsError(try PersonalContactText.sanitizeRelationship(rel65)) { error in
            XCTAssertEqual(error as? PersonalContactTextError, .tooLong(maxScalars: 64))
        }

        // NFD rejected on wire, normalized to NFC by client sanitizer.
        let nfd = "Bi\u{0300}nh"
        let nfc = "B\u{00EC}nh"
        XCTAssertFalse(nfd.unicodeScalars.elementsEqual(nfc.unicodeScalars))
        XCTAssertFalse(PersonalContactText.isCanonicalAlias(nfd))
        XCTAssertTrue(PersonalContactText.isCanonicalAlias(nfc))
        let sanitizedNFC = try XCTUnwrap(try PersonalContactText.sanitizeAlias("  \(nfd)\u{00A0}\u{3000}Nguyễn  "))
        XCTAssertTrue(sanitizedNFC.unicodeScalars.elementsEqual("\(nfc) Nguyễn".unicodeScalars))
        XCTAssertTrue(PersonalContactText.isCanonicalAlias(sanitizedNFC))

        // Bidi controls and Unicode line/paragraph separators rejected everywhere.
        for illegal in ["B\u{202E}inh", "A\u{2066}B", "A\u{061C}B", "A\u{2028}B", "A\u{2029}B", "A\u{0000}B"] {
            XCTAssertFalse(PersonalContactText.isCanonicalAlias(illegal))
            XCTAssertFalse(PersonalContactText.isCanonicalNote(illegal))
            XCTAssertThrowsError(try PersonalContactText.sanitizeAlias(illegal)) { error in
                XCTAssertEqual(error as? PersonalContactTextError, .disallowedCharacters)
            }
            XCTAssertThrowsError(try PersonalContactText.sanitizeNote(illegal)) { error in
                XCTAssertEqual(error as? PersonalContactTextError, .disallowedCharacters)
            }
        }

        // Newline rejected in alias/relationship, permitted in note between non-empty tokens.
        XCTAssertFalse(PersonalContactText.isCanonicalAlias("Binh\nNguyen"))
        XCTAssertThrowsError(try PersonalContactText.sanitizeAlias("Binh\nNguyen")) { error in
            XCTAssertEqual(error as? PersonalContactTextError, .disallowedCharacters)
        }
        XCTAssertThrowsError(try PersonalContactText.sanitizeRelationship("close\nfriend")) { error in
            XCTAssertEqual(error as? PersonalContactTextError, .disallowedCharacters)
        }

        // Valid multiline note + note sanitization (trims spaces around `\n` and leading/trailing `\n`).
        let validNote = "Met at the Hanoi meetup\n\nPrefers morning coffee"
        XCTAssertTrue(PersonalContactText.isCanonicalNote(validNote))
        XCTAssertFalse(PersonalContactText.isCanonicalNote("Line 1 \nLine 2"))
        XCTAssertFalse(PersonalContactText.isCanonicalNote("Line 1\n Line 2"))
        XCTAssertFalse(PersonalContactText.isCanonicalNote("\nLine 1"))
        XCTAssertFalse(PersonalContactText.isCanonicalNote("Line 1\n"))

        let messyNote = "\n  Met\u{00A0}at   the Hanoi meetup  \n \n  Prefers\u{3000}morning coffee  \n "
        XCTAssertEqual(try PersonalContactText.sanitizeNote(messyNote), validNote)

        // Blank / whitespace-only user input turns into `nil` (clear), while wire validator rejects it.
        for blank in ["", "   ", "\u{00A0}\u{2003}\u{3000}"] {
            XCTAssertFalse(PersonalContactText.isCanonicalAlias(blank))
            XCTAssertNil(try PersonalContactText.sanitizeAlias(blank))
            XCTAssertNil(try PersonalContactText.sanitizeRelationship(blank))
            XCTAssertNil(try PersonalContactText.sanitizeNote(blank))
        }
        XCTAssertNil(try PersonalContactText.sanitizeNote(" \n \n  "))

        // Note max length: 1000 scalars pass, 1001 rejected.
        let note1000 = String(repeating: "😀", count: 1000) // 1000 scalars, 4000 UTF-8 bytes
        XCTAssertTrue(PersonalContactText.isCanonicalNote(note1000))
        XCTAssertEqual(try PersonalContactText.sanitizeNote(note1000), note1000)
        let note1001 = String(repeating: "a", count: 1001)
        XCTAssertFalse(PersonalContactText.isCanonicalNote(note1001))
        XCTAssertThrowsError(try PersonalContactText.sanitizeNote(note1001)) { error in
            XCTAssertEqual(error as? PersonalContactTextError, .tooLong(maxScalars: 1000))
        }
    }

    // MARK: - 4. NativeDomainClient HTTP Wiring

    @MainActor
    private func makeClient(tokens: [String] = ["synthetic-bearer-token"],
                            onAuthFailure: @escaping NativeDomainClient.AuthenticationFailureObserver = { _ in })
        -> NativeDomainClient {
        var index = 0
        return NativeDomainClient(
            testAuthorization: { forceRefresh in
                if forceRefresh, index + 1 < tokens.count {
                    index += 1
                }
                return tokens[index]
            },
            protocolClasses: [PersonalContactsURLProtocol.self],
            onAuthenticationFailure: onAuthFailure
        )
    }

    private func assertNoForbiddenHeaders(_ request: URLRequest) {
        let forbidden = Set([
            "cookie", "origin", "x-atum-principal", "x-atum-controller",
            "x-atum-runtime-credential", "x-atum-executor",
        ])
        let headers = (request.allHTTPHeaderFields ?? [:]).keys.map { $0.lowercased() }
        for header in headers {
            XCTAssertFalse(forbidden.contains(header), "Forbidden header \(header) must never be emitted")
        }
    }

    private func requestBody(_ request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var out = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            out.append(buffer, count: count)
        }
        return out
    }

    @MainActor
    func testNativeDomainClientAllFiveRoutes() async throws {
        let contactID = try NativeID("0b6f1a20-0000-4000-8000-000000000001")
        let client = makeClient()

        // 1. GET /api/matrix/v1/contacts
        let listData = try packData("fixtures/list.ok.populated.json")
        PersonalContactsURLProtocol.state.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.absoluteString, "https://api.atumplatform.com/api/matrix/v1/contacts")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic-bearer-token")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
            XCTAssertNil(request.value(forHTTPHeaderField: "Content-Type"))
            self.assertNoForbiddenHeaders(request)
            return .init(status: 200, body: listData)
        }
        let list = try await client.listPersonalContacts()
        XCTAssertEqual(list.bookRevision, 2)
        XCTAssertEqual(list.contacts.count, 2)

        // 2. GET /api/matrix/v1/contacts/{contactId}
        let readData = try packData("fixtures/read.ok.json")
        PersonalContactsURLProtocol.state.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.absoluteString,
                           "https://api.atumplatform.com/api/matrix/v1/contacts/\(contactID.rawValue)")
            self.assertNoForbiddenHeaders(request)
            return .init(status: 200, body: readData)
        }
        let read = try await client.readPersonalContact(contactId: contactID)
        XCTAssertEqual(read.contact.contactId, contactID)
        XCTAssertEqual(read.contact.revision, 2)

        // 3. POST /api/matrix/v1/contacts
        let saveData = try packData("fixtures/save.response.json")
        PersonalContactsURLProtocol.state.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.absoluteString, "https://api.atumplatform.com/api/matrix/v1/contacts")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            self.assertNoForbiddenHeaders(request)
            let body = try XCTUnwrap(self.requestBody(request))
            let decoded = try PersonalContactsWire.decodeClient(PersonalContactSaveRequest.self, from: body)
            XCTAssertEqual(decoded.expectedBookRevision, 0)
            XCTAssertEqual(decoded.subjectMatrixUser.rawValue, "@binh:chat.example")
            return .init(status: 201, body: saveData)
        }
        let saveReq = try PersonalContactSaveRequest(expectedBookRevision: 0,
                                                     subjectMatrixUser: NativeMatrixUser("@binh:chat.example"),
                                                     alias: "Bình",
                                                     relationship: "friend",
                                                     note: "Met at the Hanoi meetup")
        let saved = try await client.savePersonalContact(saveReq)
        XCTAssertEqual(saved.bookRevision, 1)
        XCTAssertEqual(saved.contact.contactId, contactID)

        // 4. PATCH /api/matrix/v1/contacts/{contactId}
        let updateData = try packData("fixtures/update.response.json")
        PersonalContactsURLProtocol.state.handler = { request in
            XCTAssertEqual(request.httpMethod, "PATCH")
            XCTAssertEqual(request.url?.absoluteString,
                           "https://api.atumplatform.com/api/matrix/v1/contacts/\(contactID.rawValue)")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            self.assertNoForbiddenHeaders(request)
            let body = try XCTUnwrap(self.requestBody(request))
            let decoded = try PersonalContactsWire.decodeClient(PersonalContactUpdateRequest.self, from: body)
            XCTAssertEqual(decoded.expectedRevision, 1)
            XCTAssertEqual(decoded.alias, .set("Bình Nguyễn"))
            XCTAssertEqual(decoded.relationship, .unchanged)
            XCTAssertEqual(decoded.note, .clear)
            return .init(status: 200, body: updateData)
        }
        let updateReq = try PersonalContactUpdateRequest(expectedRevision: 1,
                                                         alias: .set("Bình Nguyễn"),
                                                         relationship: .unchanged,
                                                         note: .clear)
        let updated = try await client.updatePersonalContact(contactId: contactID, updateReq)
        XCTAssertEqual(updated.bookRevision, 2)
        XCTAssertEqual(updated.contact.revision, 2)

        // 5. DELETE /api/matrix/v1/contacts/{contactId}
        let removeData = try packData("fixtures/remove.response.json")
        PersonalContactsURLProtocol.state.handler = { request in
            XCTAssertEqual(request.httpMethod, "DELETE")
            XCTAssertEqual(request.url?.absoluteString,
                           "https://api.atumplatform.com/api/matrix/v1/contacts/\(contactID.rawValue)")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            self.assertNoForbiddenHeaders(request)
            let body = try XCTUnwrap(self.requestBody(request))
            let decoded = try PersonalContactsWire.decodeClient(PersonalContactRemoveRequest.self, from: body)
            XCTAssertEqual(decoded.expectedRevision, 2)
            return .init(status: 200, body: removeData)
        }
        let removed = try await client.removePersonalContact(contactId: contactID,
                                                             try PersonalContactRemoveRequest(expectedRevision: 2))
        XCTAssertEqual(removed.bookRevision, 3)
        XCTAssertEqual(removed.contactId, contactID)
        XCTAssertTrue(removed.removed)
    }

    @MainActor
    func testNativeDomainClientRejectsInvalidContactIDPathsBeforeNetwork() async throws {
        var hitNetwork = false
        PersonalContactsURLProtocol.state.handler = { _ in
            hitNetwork = true
            return .init(status: 200, body: Data())
        }
        let client = makeClient()
        let updateReq = try PersonalContactUpdateRequest(expectedRevision: 1, alias: .clear)
        let removeReq = try PersonalContactRemoveRequest(expectedRevision: 1)

        for badID in ["", "../aliases", "not-a-uuid", "0B6F1A20-0000-4000-8000-000000000001",
                      "0b6f1a20-0000-4000-8000-000000000001/extra",
                      "0b6f1a20-0000-4000-8000-000000000001?foo=bar"] {
            do {
                _ = try await client.readPersonalContact(contactId: badID)
                XCTFail("Expected invalidRequest for read \(badID)")
            } catch NativeDomainClientFailure.invalidRequest {}

            do {
                _ = try await client.updatePersonalContact(contactId: badID, updateReq)
                XCTFail("Expected invalidRequest for update \(badID)")
            } catch NativeDomainClientFailure.invalidRequest {}

            do {
                _ = try await client.removePersonalContact(contactId: badID, removeReq)
                XCTFail("Expected invalidRequest for remove \(badID)")
            } catch NativeDomainClientFailure.invalidRequest {}
        }
        XCTAssertFalse(hitNetwork, "Invalid contact IDs must never reach the network")
    }

    @MainActor
    func testNativeDomainClientTypedErrorAndConflictPayloads() async throws {
        let client = makeClient()
        let saveReq = try PersonalContactSaveRequest(expectedBookRevision: 0,
                                                     subjectMatrixUser: NativeMatrixUser("@binh:chat.example"))

        // 404 not_found (default-OFF feature flag)
        let notFoundBody = try packData("fixtures/error.not-found.json")
        PersonalContactsURLProtocol.state.handler = { _ in .init(status: 404, body: notFoundBody) }
        do {
            _ = try await client.listPersonalContacts()
            XCTFail("Expected PersonalContactsWireError.notFound")
        } catch PersonalContactsWireError.notFound {}

        // 404 subject_unavailable
        let subjectUnavailableBody = try packData("fixtures/error.subject-unavailable.json")
        PersonalContactsURLProtocol.state.handler = { _ in .init(status: 404, body: subjectUnavailableBody) }
        do {
            _ = try await client.savePersonalContact(saveReq)
            XCTFail("Expected PersonalContactsWireError.subjectUnavailable")
        } catch PersonalContactsWireError.subjectUnavailable {}

        // 409 conflict (scope: book, current: null)
        let bookNullBody = try packData("fixtures/conflict.book.null.json")
        PersonalContactsURLProtocol.state.handler = { _ in .init(status: 409, body: bookNullBody) }
        do {
            _ = try await client.savePersonalContact(saveReq)
            XCTFail("Expected conflict(book, nil)")
        } catch let PersonalContactsWireError.conflict(conflict) {
            XCTAssertEqual(conflict.scope, .book)
            XCTAssertNil(conflict.current)
            XCTAssertEqual(conflict.bookRevision, 2)
        }

        // 409 conflict (scope: book, current: Contact)
        let bookCurrentBody = try packData("fixtures/conflict.book.current.json")
        PersonalContactsURLProtocol.state.handler = { _ in .init(status: 409, body: bookCurrentBody) }
        do {
            _ = try await client.savePersonalContact(saveReq)
            XCTFail("Expected conflict(book, contact)")
        } catch let PersonalContactsWireError.conflict(conflict) {
            XCTAssertEqual(conflict.scope, .book)
            XCTAssertEqual(conflict.current?.revision, 2)
            XCTAssertEqual(conflict.bookRevision, 2)
        }

        // 409 conflict (scope: contact, current: Contact)
        let contactCurrentBody = try packData("fixtures/conflict.contact.current.json")
        let contactID = try NativeID("0b6f1a20-0000-4000-8000-000000000001")
        PersonalContactsURLProtocol.state.handler = { _ in .init(status: 409, body: contactCurrentBody) }
        do {
            _ = try await client.updatePersonalContact(contactId: contactID,
                                                       try PersonalContactUpdateRequest(expectedRevision: 1,
                                                                                        alias: .clear))
            XCTFail("Expected conflict(contact, contact)")
        } catch let PersonalContactsWireError.conflict(conflict) {
            XCTAssertEqual(conflict.scope, .contact)
            XCTAssertEqual(conflict.current?.contactId, contactID)
            XCTAssertEqual(conflict.bookRevision, 2)
        }

        // 409 limit_reached
        let limitBody = try packData("fixtures/limit-reached.response.json")
        PersonalContactsURLProtocol.state.handler = { _ in .init(status: 409, body: limitBody) }
        do {
            _ = try await client.savePersonalContact(saveReq)
            XCTFail("Expected limitReached")
        } catch let PersonalContactsWireError.limitReached(limit) {
            XCTAssertEqual(limit.limit, 500)
            XCTAssertEqual(limit.bookRevision, 500)
        }

        // 503 unavailable
        let unavailableBody = try packData("fixtures/error.unavailable.json")
        PersonalContactsURLProtocol.state.handler = { _ in .init(status: 503, body: unavailableBody) }
        do {
            _ = try await client.listPersonalContacts()
            XCTFail("Expected unavailable")
        } catch PersonalContactsWireError.unavailable {}

        // 429 rate_limited with Retry-After
        let rateLimitedBody = Data(#"{"schemaVersion":1,"error":"rate_limited"}"#.utf8)
        PersonalContactsURLProtocol.state.handler = { _ in
            .init(status: 429, headers: ["Retry-After": "45"], body: rateLimitedBody)
        }
        do {
            _ = try await client.listPersonalContacts()
            XCTFail("Expected rateLimited")
        } catch let PersonalContactsWireError.rateLimited(retryAfterSeconds: seconds) {
            XCTAssertEqual(seconds, 45)
        }

        // 409 conflict missing `current` key must be rejected as invalidResponse.
        let missingCurrentBody = try packData("fixtures/conflict.missing-current.reject.json")
        PersonalContactsURLProtocol.state.handler = { _ in .init(status: 409, body: missingCurrentBody) }
        do {
            _ = try await client.savePersonalContact(saveReq)
            XCTFail("Expected invalidResponse for malformed conflict")
        } catch NativeDomainClientFailure.invalidResponse {}

        // 401 triggers single-flight refresh and retries once.
        let emptyListBody = try packData("fixtures/list.ok.empty.json")
        let unauthBody = Data(#"{"schemaVersion":1,"error":"unauthenticated"}"#.utf8)
        var seenTokens: [String] = []
        PersonalContactsURLProtocol.state.handler = { request in
            let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
            seenTokens.append(auth)
            if seenTokens.count == 1 {
                return .init(status: 401, body: unauthBody)
            }
            return .init(status: 200, body: emptyListBody)
        }
        let refreshClient = makeClient(tokens: ["stale-token", "fresh-token"])
        let refreshedList = try await refreshClient.listPersonalContacts()
        XCTAssertEqual(refreshedList.bookRevision, 0)
        XCTAssertEqual(seenTokens, ["Bearer stale-token", "Bearer fresh-token"])
    }

    // MARK: - 5. PersonalContactsStore

    @MainActor
    func testStoreGenerationFencingDiscardsLateResponsesAcrossSignOutAndRebind() async throws {
        let contact = try makeContact()
        let firstAPI = MockPersonalContactsAPI()
        let secondAPI = MockPersonalContactsAPI()

        let store = PersonalContactsStore()
        store.bind(owner: "@an:chat.example", api: firstAPI)

        var releaseFirstList: CheckedContinuation<PersonalContactsListResponse, any Error>?
        firstAPI.onList = {
            try await withCheckedThrowingContinuation { continuation in
                releaseFirstList = continuation
            }
        }

        // Start refresh for first session of @an:chat.example.
        let inFlight = Task { await store.refresh() }
        // Yield until the mock handler suspends.
        while releaseFirstList == nil { await Task.yield() }
        XCTAssertEqual(store.state, .loading)

        // Sign out, then sign back in as the SAME account (A -> signed out -> A).
        store.signOut()
        XCTAssertNil(store.owner)
        XCTAssertEqual(store.state, .idle)
        XCTAssertTrue(store.contacts.isEmpty)

        store.bind(owner: "@an:chat.example", api: secondAPI)
        XCTAssertEqual(store.state, .idle)

        // Now deliver the late response from the prior session.
        releaseFirstList?.resume(returning: try PersonalContactsListResponse(bookRevision: 9, contacts: [contact]))
        await inFlight.value

        // Late response MUST be discarded!
        XCTAssertEqual(store.state, .idle)
        XCTAssertNil(store.bookRevision)
        XCTAssertTrue(store.contacts.isEmpty)
        XCTAssertNil(store.contact(id: contact.contactId))
        XCTAssertNil(store.contact(forSubject: "@binh:chat.example"))
    }

    @MainActor
    func testStoreRead503PreservesLoadedContactsAndMarksStale() async throws {
        let contact = try makeContact()
        let api = MockPersonalContactsAPI()
        let store = PersonalContactsStore()
        store.bind(owner: "@an:chat.example", api: api)

        // First read fails with 503 -> MUST NOT fabricate empty book!
        api.onList = { throw PersonalContactsWireError.unavailable }
        await store.refresh()
        XCTAssertEqual(store.state, .failed(.unavailable))
        XCTAssertNil(store.bookRevision)
        XCTAssertFalse(store.isStale)
        XCTAssertEqual(store.lastError, .unavailable)

        // Authoritative 200 populates store and indexes by contactId and subject.matrixUser.
        api.onList = { try PersonalContactsListResponse(bookRevision: 2, contacts: [contact]) }
        await store.refresh()
        XCTAssertEqual(store.state, .loaded(bookRevision: 2, contacts: [contact]))
        XCTAssertEqual(store.bookRevision, 2)
        XCTAssertFalse(store.isStale)
        XCTAssertNil(store.lastError)
        XCTAssertEqual(store.contact(id: contact.contactId), contact)
        XCTAssertEqual(store.contact(forSubject: "@binh:chat.example"), contact)
        // Never keyed by alias/display name.
        XCTAssertNil(store.contact(forSubject: "Bình"))

        // Subsequent transient 503 preserves loaded contacts & bookRevision and marks stale.
        api.onList = { throw PersonalContactsWireError.unavailable }
        await store.refresh()
        XCTAssertEqual(store.state, .loaded(bookRevision: 2, contacts: [contact]))
        XCTAssertEqual(store.contacts, [contact])
        XCTAssertEqual(store.bookRevision, 2)
        XCTAssertTrue(store.isStale)
        XCTAssertEqual(store.lastError, .unavailable)

        // Recovery clears stale & lastError.
        api.onList = { try PersonalContactsListResponse(bookRevision: 2, contacts: [contact]) }
        await store.refresh()
        XCTAssertFalse(store.isStale)
        XCTAssertNil(store.lastError)
        XCTAssertEqual(store.contacts, [contact])
    }

    @MainActor
    func testStoreFeatureDisabled404EntersUnavailableWithoutErrorBanner() async throws {
        let api = MockPersonalContactsAPI()
        api.onList = { throw PersonalContactsWireError.notFound }

        let store = PersonalContactsStore()
        store.bind(owner: "@an:chat.example", api: api)
        await store.refresh()

        XCTAssertEqual(store.state, .unavailable)
        XCTAssertNil(store.bookRevision)
        XCTAssertTrue(store.contacts.isEmpty)
        XCTAssertFalse(store.isStale)
        XCTAssertNil(store.lastError, "Default-OFF 404 not_found must not raise an error banner")
    }

    @MainActor
    func testStoreSaveUpdateConflictAndHardDeleteLifecycle() async throws {
        let binhV1 = try makeContact(id: "0b6f1a20-0000-4000-8000-000000000001",
                                     matrixUser: "@binh:chat.example",
                                     alias: "Bình",
                                     revision: 1)
        let binhV2 = try makeContact(id: "0b6f1a20-0000-4000-8000-000000000001",
                                     matrixUser: "@binh:chat.example",
                                     alias: "Bình Nguyễn",
                                     note: "Updated on desktop",
                                     revision: 2,
                                     updatedAt: "2026-12-13T02:10:00Z")
        let chiV1 = try makeContact(id: "0b6f1a20-0000-4000-8000-000000000002",
                                    matrixUser: "@chi:chat.example",
                                    state: .unavailable,
                                    alias: "Chi",
                                    relationship: nil,
                                    note: nil,
                                    revision: 1)

        let api = MockPersonalContactsAPI()
        api.onList = { try PersonalContactsListResponse(bookRevision: 0, contacts: []) }

        let store = PersonalContactsStore()
        store.bind(owner: "@an:chat.example", api: api)
        await store.refresh()
        XCTAssertEqual(store.state, .loaded(bookRevision: 0, contacts: []))

        // Save Bình (201) -> adopts contact and bookRevision 1.
        api.onSave = { req in
            XCTAssertEqual(req.expectedBookRevision, 0)
            return try PersonalContactSaveResponse(bookRevision: 1, contact: binhV1)
        }
        let savedBinh = try await store.save(subjectMatrixUser: NativeMatrixUser("@binh:chat.example"),
                                             alias: "Bình",
                                             relationship: "friend",
                                             note: "Met at the Hanoi meetup")
        XCTAssertEqual(savedBinh, binhV1)
        XCTAssertEqual(store.bookRevision, 1)
        XCTAssertEqual(store.contact(forSubject: "@binh:chat.example"), binhV1)

        // Update Bình encounters 409 conflict (scope: contact) -> adopts server current (v2) + bookRevision 2!
        let contactConflict = try PersonalContactsConflict(scope: .contact, current: binhV2, bookRevision: 2)
        api.onUpdate = { id, req in
            XCTAssertEqual(id, binhV1.contactId)
            XCTAssertEqual(req.expectedRevision, 1)
            throw PersonalContactsWireError.conflict(contactConflict)
        }
        do {
            _ = try await store.update(contactId: binhV1.contactId, alias: .set("Bình Local"))
            XCTFail("Expected conflict")
        } catch let PersonalContactsFailure.conflict(conflict) {
            XCTAssertEqual(conflict, contactConflict)
        }
        XCTAssertEqual(store.bookRevision, 2)
        XCTAssertEqual(store.contact(id: binhV1.contactId), binhV2)
        XCTAssertEqual(store.contact(forSubject: "@binh:chat.example")?.alias, "Bình Nguyễn")
        XCTAssertFalse(store.isStale)

        // Save Chi hits 409 book conflict where server already has Chi -> adopts Chi + bookRevision 3!
        let bookConflictWithCurrent = try PersonalContactsConflict(scope: .book, current: chiV1, bookRevision: 3)
        api.onSave = { _ in throw PersonalContactsWireError.conflict(bookConflictWithCurrent) }
        do {
            _ = try await store.save(subjectMatrixUser: NativeMatrixUser("@chi:chat.example"), alias: "Chi")
            XCTFail("Expected book conflict")
        } catch let PersonalContactsFailure.conflict(conflict) {
            XCTAssertEqual(conflict.scope, .book)
        }
        XCTAssertEqual(store.bookRevision, 3)
        XCTAssertEqual(store.contact(id: chiV1.contactId), chiV1)
        XCTAssertEqual(store.contact(forSubject: "@chi:chat.example"), chiV1)
        XCTAssertTrue(store.isStale)

        // Save Chi again with book conflict current == nil -> evicts Chi & adopts bookRevision 4!
        let bookConflictNull = try PersonalContactsConflict(scope: .book, current: nil, bookRevision: 4)
        api.onSave = { _ in throw PersonalContactsWireError.conflict(bookConflictNull) }
        do {
            _ = try await store.save(subjectMatrixUser: NativeMatrixUser("@chi:chat.example"), alias: "Chi")
            XCTFail("Expected book conflict with nil current")
        } catch let PersonalContactsFailure.conflict(conflict) {
            XCTAssertNil(conflict.current)
        }
        XCTAssertEqual(store.bookRevision, 4)
        XCTAssertNil(store.contact(id: chiV1.contactId))
        XCTAssertNil(store.contact(forSubject: "@chi:chat.example"))

        // Hard delete Bình (200) -> immediately evicts Bình and updates bookRevision to 5!
        api.onRemove = { id, req in
            XCTAssertEqual(id, binhV2.contactId)
            XCTAssertEqual(req.expectedRevision, 2)
            return try PersonalContactRemoveResponse(bookRevision: 5, contactId: binhV2.contactId)
        }
        let removal = try await store.remove(contactId: binhV2.contactId)
        XCTAssertTrue(removal.removed)
        XCTAssertEqual(store.bookRevision, 5)
        XCTAssertTrue(store.contacts.isEmpty)
        XCTAssertNil(store.contact(id: binhV2.contactId))
        XCTAssertNil(store.contact(forSubject: "@binh:chat.example"))
        XCTAssertEqual(store.state, .loaded(bookRevision: 5, contacts: []))
    }

    @MainActor
    func testLatePatchConflictAndReadCannotResurrectDeletedContactOrRewindBookRevision() async throws {
        let contactA = try makeContact(id: "0b6f1a20-0000-4000-8000-000000000010",
                                       matrixUser: "@alice:chat.example",
                                       alias: "Alice",
                                       revision: 1)
        let contactAV2 = try makeContact(id: "0b6f1a20-0000-4000-8000-000000000010",
                                         matrixUser: "@alice:chat.example",
                                         alias: "Alice Updated",
                                         revision: 2,
                                         updatedAt: "2026-12-13T02:15:00Z")

        let api = MockPersonalContactsAPI()
        api.onList = { try PersonalContactsListResponse(bookRevision: 10, contacts: [contactA]) }

        let store = PersonalContactsStore()
        store.bind(owner: "@an:chat.example", api: api)
        await store.refresh()
        XCTAssertEqual(store.bookRevision, 10)
        XCTAssertTrue(store.hasCompleteSnapshot)
        XCTAssertFalse(store.isStale)

        // Start a PATCH on contact A that suspends at rev 11 while another device deletes A at rev 12.
        var releasePatch: CheckedContinuation<PersonalContactUpdateResponse, any Error>?
        api.onUpdate = { _, _ in
            try await withCheckedThrowingContinuation { releasePatch = $0 }
        }
        let patchTask = Task {
            try await store.update(contactId: contactA.contactId, alias: .set("Alice Updated"))
        }
        while releasePatch == nil { await Task.yield() }

        // Meanwhile refresh observes rev 12 where A was deleted.
        api.onList = { try PersonalContactsListResponse(bookRevision: 12, contacts: []) }
        await store.refresh()
        XCTAssertEqual(store.bookRevision, 12)
        XCTAssertTrue(store.contacts.isEmpty)
        XCTAssertNil(store.contact(id: contactA.contactId))

        // Late PATCH response at bookRevision 11 arrives -> MUST NOT resurrect A or rewind bookRevision!
        releasePatch?.resume(returning: try PersonalContactUpdateResponse(bookRevision: 11, contact: contactAV2))
        _ = try await patchTask.value
        XCTAssertEqual(store.bookRevision, 12)
        XCTAssertTrue(store.contacts.isEmpty)
        XCTAssertNil(store.contact(id: contactA.contactId))
        XCTAssertNil(store.contact(forSubject: "@alice:chat.example"))
        XCTAssertEqual(store.state, .loaded(bookRevision: 12, contacts: []))

        // Late 409 conflict at rev 11 and late item read at rev 11 also must not resurrect or rewind.
        api.onUpdate = { _, _ in
            throw PersonalContactsWireError.conflict(
                try PersonalContactsConflict(scope: .contact, current: contactAV2, bookRevision: 11)
            )
        }
        do {
            _ = try await store.update(contactId: contactA.contactId, expectedRevision: 1, alias: .set("Again"))
            XCTFail("Expected conflict")
        } catch PersonalContactsFailure.conflict {}
        XCTAssertEqual(store.bookRevision, 12)
        XCTAssertTrue(store.contacts.isEmpty)
        XCTAssertNil(store.contact(id: contactA.contactId))

        api.onRead = { _ in try PersonalContactReadResponse(bookRevision: 11, contact: contactAV2) }
        _ = try await store.read(contactId: contactA.contactId)
        XCTAssertEqual(store.bookRevision, 12)
        XCTAssertTrue(store.contacts.isEmpty)
        XCTAssertNil(store.contact(id: contactA.contactId))

        // Late limit_reached at rev 11 must not rewind bookRevision either.
        api.onSave = { _ in
            throw PersonalContactsWireError.limitReached(
                try PersonalContactsLimitReached(bookRevision: 11)
            )
        }
        do {
            _ = try await store.save(subjectMatrixUser: NativeMatrixUser("@bob:chat.example"), alias: "Bob")
            XCTFail("Expected limitReached")
        } catch PersonalContactsFailure.limitReached {}
        XCTAssertEqual(store.bookRevision, 12)
    }

    @MainActor
    func testSingleItemResponsesKeepRevisionGapsStaleAndNeverFabricateLoadedBookOnEmptyCache() async throws {
        let contactA = try makeContact(id: "0b6f1a20-0000-4000-8000-000000000020",
                                       matrixUser: "@alice:chat.example",
                                       alias: "Alice",
                                       revision: 1)
        let contactAV2 = try makeContact(id: "0b6f1a20-0000-4000-8000-000000000020",
                                         matrixUser: "@alice:chat.example",
                                         alias: "Alice v2",
                                         revision: 2,
                                         updatedAt: "2026-12-13T02:20:00Z")
        let contactB = try makeContact(id: "0b6f1a20-0000-4000-8000-000000000021",
                                       matrixUser: "@bob:chat.example",
                                       alias: "Bob",
                                       revision: 1)

        // 1. Item read on an empty cache caches lookup by ID/subject, marks stale, and does NOT publish .loaded.
        let coldAPI = MockPersonalContactsAPI()
        coldAPI.onRead = { _ in try PersonalContactReadResponse(bookRevision: 10, contact: contactA) }
        let coldStore = PersonalContactsStore()
        coldStore.bind(owner: "@an:chat.example", api: coldAPI)

        let readA = try await coldStore.read(contactId: contactA.contactId)
        XCTAssertEqual(readA, contactA)
        XCTAssertFalse(coldStore.hasCompleteSnapshot)
        XCTAssertTrue(coldStore.isStale)
        XCTAssertEqual(coldStore.state, .idle)
        XCTAssertTrue(coldStore.contacts.isEmpty)
        XCTAssertEqual(coldStore.contact(id: contactA.contactId), contactA)
        XCTAssertEqual(coldStore.bookRevision, 10)

        // Refreshing reconciles the complete snapshot at rev 10 and clears staleness.
        coldAPI.onList = { try PersonalContactsListResponse(bookRevision: 10, contacts: [contactA, contactB]) }
        await coldStore.refresh()
        XCTAssertTrue(coldStore.hasCompleteSnapshot)
        XCTAssertFalse(coldStore.isStale)
        XCTAssertEqual(coldStore.state, .loaded(bookRevision: 10, contacts: [contactA, contactB]))

        // 2. Revision gap (10 -> 12: another device deleted B at 11, phone edits A at 12):
        //    updates A and advances bookRevision to 12, but keeps isStale = true until refresh reconciles!
        coldAPI.onUpdate = { _, _ in try PersonalContactUpdateResponse(bookRevision: 12, contact: contactAV2) }
        _ = try await coldStore.update(contactId: contactA.contactId, alias: .set("Alice v2"))
        XCTAssertEqual(coldStore.bookRevision, 12)
        XCTAssertEqual(coldStore.contact(id: contactA.contactId), contactAV2)
        XCTAssertTrue(coldStore.isStale, "Revision gap 10 -> 12 must remain stale until a list refresh reconciles")

        // List refresh at rev 12 reconciles the deletion of B and clears staleness.
        coldAPI.onList = { try PersonalContactsListResponse(bookRevision: 12, contacts: [contactAV2]) }
        await coldStore.refresh()
        XCTAssertFalse(coldStore.isStale)
        XCTAssertEqual(coldStore.contacts, [contactAV2])
        XCTAssertNil(coldStore.contact(id: contactB.contactId))
        XCTAssertEqual(coldStore.state, .loaded(bookRevision: 12, contacts: [contactAV2]))
    }

    func testResponseBodyCeilingAcceptsMax500ContactUTF8Book() {
        // 500 contacts × (~5,100 bytes max UTF-8 payload each) ≈ 2.55 MB must fit below the response ceiling.
        XCTAssertGreaterThanOrEqual(PersonalContactsContract.maximumResponseBodyBytes, 3_000_000)
    }

    @MainActor
    func testFirstLoadTransientFailurePreservesPartialRevisionFenceAgainstLateReads() async throws {
        let contactV2 = try makeContact(id: "0b6f1a20-0000-4000-8000-000000000030",
                                        matrixUser: "@alice:chat.example",
                                        alias: "Alice v2",
                                        revision: 2,
                                        updatedAt: "2026-12-13T02:25:00Z")
        let staleV1 = try makeContact(id: "0b6f1a20-0000-4000-8000-000000000030",
                                      matrixUser: "@alice:chat.example",
                                      alias: "Alice stale",
                                      revision: 1)

        let api = MockPersonalContactsAPI()
        let store = PersonalContactsStore()
        store.bind(owner: "@an:chat.example", api: api)

        // Direct item read establishes revision fence 12 before any complete snapshot exists.
        api.onRead = { _ in try PersonalContactReadResponse(bookRevision: 12, contact: contactV2) }
        _ = try await store.read(contactId: contactV2.contactId)
        XCTAssertEqual(store.bookRevision, 12)
        XCTAssertFalse(store.hasCompleteSnapshot)
        XCTAssertEqual(store.contact(id: contactV2.contactId), contactV2)

        // First list refresh hits 503 -> moves to .failed(.unavailable) WITHOUT erasing bookRevision 12 or partial index!
        api.onList = { throw PersonalContactsWireError.unavailable }
        await store.refresh()
        XCTAssertEqual(store.state, .failed(.unavailable))
        XCTAssertEqual(store.bookRevision, 12)
        XCTAssertFalse(store.hasCompleteSnapshot)
        XCTAssertTrue(store.isStale)
        XCTAssertEqual(store.contact(id: contactV2.contactId), contactV2)

        // A late rev-11 response is still blocked by the preserved rev-12 fence.
        api.onRead = { _ in try PersonalContactReadResponse(bookRevision: 11, contact: staleV1) }
        _ = try await store.read(contactId: contactV2.contactId)
        XCTAssertEqual(store.bookRevision, 12)
        XCTAssertEqual(store.contact(id: contactV2.contactId), contactV2)
    }

    @MainActor
    func testFirstLoadOlderListRetriesAndNeverSticksInLoading() async throws {
        let contactA = try makeContact(id: "0b6f1a20-0000-4000-8000-000000000040",
                                       matrixUser: "@alice:chat.example",
                                       alias: "Alice",
                                       revision: 2)
        let contactB = try makeContact(id: "0b6f1a20-0000-4000-8000-000000000041",
                                       matrixUser: "@bob:chat.example",
                                       alias: "Bob",
                                       revision: 1)

        // Case 1: First refresh returns rev 11 after item read moved fence to rev 12; retry fetches rev 12 and succeeds.
        let api = MockPersonalContactsAPI()
        let store = PersonalContactsStore()
        store.bind(owner: "@an:chat.example", api: api)

        var listCalls = 0
        var releaseFirstList: CheckedContinuation<PersonalContactsListResponse, any Error>?
        api.onList = {
            listCalls += 1
            if listCalls == 1 {
                return try await withCheckedThrowingContinuation { releaseFirstList = $0 }
            }
            return try PersonalContactsListResponse(bookRevision: 12, contacts: [contactA, contactB])
        }
        api.onRead = { _ in try PersonalContactReadResponse(bookRevision: 12, contact: contactA) }

        let firstRefresh = Task { await store.refresh() }
        while releaseFirstList == nil { await Task.yield() }
        XCTAssertEqual(store.state, .loading)

        _ = try await store.read(contactId: contactA.contactId)
        XCTAssertEqual(store.bookRevision, 12)

        releaseFirstList?.resume(returning: try PersonalContactsListResponse(bookRevision: 11, contacts: [contactB]))
        await firstRefresh.value
        XCTAssertEqual(listCalls, 2)
        XCTAssertTrue(store.hasCompleteSnapshot)
        XCTAssertFalse(store.isStale)
        XCTAssertEqual(store.state, .loaded(bookRevision: 12, contacts: [contactA, contactB]))

        // Case 2: If even the retry returns an older revision, store exits .loading cleanly into .failed(.unavailable).
        let laggingAPI = MockPersonalContactsAPI()
        let laggingStore = PersonalContactsStore()
        laggingStore.bind(owner: "@an:chat.example", api: laggingAPI)
        laggingAPI.onRead = { _ in try PersonalContactReadResponse(bookRevision: 12, contact: contactA) }
        _ = try await laggingStore.read(contactId: contactA.contactId)
        laggingAPI.onList = { try PersonalContactsListResponse(bookRevision: 11, contacts: [contactB]) }

        await laggingStore.refresh()
        XCTAssertEqual(laggingStore.state, .failed(.unavailable))
        XCTAssertEqual(laggingStore.bookRevision, 12)
        XCTAssertFalse(laggingStore.hasCompleteSnapshot)
        XCTAssertTrue(laggingStore.isStale)
        XCTAssertEqual(laggingStore.contact(id: contactA.contactId), contactA)
    }

    // MARK: - 6. Slice 2 review R1: confirmed availability and revision fences

    @MainActor
    func testFirstLoadTransportFailureNeverConfirmsAvailability() async throws {
        let api = MockPersonalContactsAPI()
        let store = PersonalContactsStore()
        store.bind(owner: "@an:chat.example", api: api)
        XCTAssertFalse(store.hasConfirmedAvailability)

        // (a) Offline before the service ever answered: fail closed.
        api.onList = { throw NativeDomainClientFailure.transportUnavailable }
        await store.refresh()
        XCTAssertEqual(store.state, .failed(.transportUnavailable))
        XCTAssertFalse(store.hasConfirmedAvailability)

        // A cancelled request proves nothing either.
        api.onList = { throw NativeDomainClientFailure.cancelled }
        await store.refresh()
        XCTAssertFalse(store.hasConfirmedAvailability)

        // A transport-level authentication challenge refusal never proves Contacts is enabled.
        api.onList = { throw NativeDomainClientFailure.authenticationRefused }
        await store.refresh()
        XCTAssertEqual(store.state, .failed(.unauthenticated))
        XCTAssertFalse(store.hasConfirmedAvailability)

        // A decoded Contacts 401 envelope DOES prove the Contacts service answered.
        api.onList = { throw PersonalContactsWireError.unauthenticated }
        await store.refresh()
        XCTAssertEqual(store.state, .failed(.unauthenticated))
        XCTAssertTrue(store.hasConfirmedAvailability)
    }

    @MainActor
    func testServiceAnswersConfirmAvailabilityAndOfflineAfterwardKeepsIt() async throws {
        let api = MockPersonalContactsAPI()
        let store = PersonalContactsStore()
        store.bind(owner: "@an:chat.example", api: api)

        // (b) A first-load 503 is the service answering: confirmed.
        api.onList = { throw PersonalContactsWireError.unavailable }
        await store.refresh()
        XCTAssertEqual(store.state, .failed(.unavailable))
        XCTAssertTrue(store.hasConfirmedAvailability)

        // A loaded book confirms too.
        api.onList = { try PersonalContactsListResponse(bookRevision: 1, contacts: [try self.makeContact()]) }
        await store.refresh()
        XCTAssertTrue(store.hasConfirmedAvailability)

        // (c) Offline later: still confirmed, book kept and marked stale.
        api.onList = { throw NativeDomainClientFailure.transportUnavailable }
        await store.refresh()
        XCTAssertTrue(store.hasConfirmedAvailability)
        XCTAssertTrue(store.isStale)
        XCTAssertEqual(store.contacts.count, 1)

        // The feature switching off clears it, as does a new binding.
        api.onList = { throw PersonalContactsWireError.notFound }
        await store.refresh()
        XCTAssertEqual(store.state, .unavailable)
        XCTAssertFalse(store.hasConfirmedAvailability)

        api.onList = { throw PersonalContactsWireError.unavailable }
        await store.refresh()
        XCTAssertTrue(store.hasConfirmedAvailability)
        store.bind(owner: "@other:chat.example", api: api)
        XCTAssertFalse(store.hasConfirmedAvailability)
        store.signOut()
        XCTAssertFalse(store.hasConfirmedAvailability)
    }

    @MainActor
    func testCardFencesUpdateAndRemoveOnTheLoadedRevisionAfterABackgroundRefresh() async throws {
        let v1 = try makeContact(alias: "Bình", relationship: "Friend", note: "Hanoi", revision: 1)
        let v2 = try makeContact(alias: "Anh Bình", relationship: "Friend", note: "Hanoi", revision: 2,
                                 updatedAt: "2026-12-13T03:00:00Z")
        let api = MockPersonalContactsAPI()
        let store = PersonalContactsStore()
        store.bind(owner: "@an:chat.example", api: api)
        api.onList = { try PersonalContactsListResponse(bookRevision: 1, contacts: [v1]) }
        await store.refresh()

        // The card opens on v1, then a background refresh adopts v2.
        var card = PersonalContactCardSession(subject: "@binh:chat.example",
                                              opening: store.contact(forSubject: "@binh:chat.example"))
        api.onList = { try PersonalContactsListResponse(bookRevision: 2, contacts: [v2]) }
        await store.refresh()
        XCTAssertEqual(store.contact(id: v1.contactId)?.revision, 2)

        // The person edits only the note: the patch leaves alias alone and is
        // fenced on v1, so the server refuses rather than overwrite v2's alias.
        card.fields.note = "Hanoi meetup"
        guard case let .success(.update(contactId, expectedRevision, alias, relationship, note)) = card.submission() else {
            return XCTFail("expected an update")
        }
        XCTAssertEqual(expectedRevision, 1)
        XCTAssertEqual(alias, .unchanged)
        XCTAssertEqual(relationship, .unchanged)
        XCTAssertEqual(note, .set("Hanoi meetup"))

        var sentRevision: Int?
        api.onUpdate = { _, request in
            sentRevision = request.expectedRevision
            throw PersonalContactsWireError.conflict(
                try PersonalContactsConflict(scope: .contact, current: v2, bookRevision: 2))
        }
        do {
            _ = try await store.update(contactId: contactId, expectedRevision: expectedRevision,
                                       alias: alias, relationship: relationship, note: note)
            XCTFail("expected a conflict")
        } catch let failure as PersonalContactsFailure {
            XCTAssertEqual(sentRevision, 1)
            card.settle(failure, operation: .update)
        }
        XCTAssertEqual(card.notice, .conflictUpdated)
        XCTAssertEqual(card.base, v2)
        XCTAssertEqual(card.fields.alias, "Anh Bình", "the form now shows what changed elsewhere")

        // Remove is fenced on what the card shows (v2 now), never a newer copy.
        XCTAssertEqual(card.removal?.expectedRevision, 2)
        var removeRevision: Int?
        api.onRemove = { id, request in
            removeRevision = request.expectedRevision
            return try PersonalContactRemoveResponse(bookRevision: 3, contactId: id)
        }
        _ = try await store.remove(contactId: v1.contactId, expectedRevision: 2)
        XCTAssertEqual(removeRevision, 2)
    }
}

// MARK: - Test Doubles

private final class PersonalContactsURLProtocol: URLProtocol {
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
private final class MockPersonalContactsAPI: PersonalContactsAPI {
    var onList: (() async throws -> PersonalContactsListResponse)?
    var onRead: ((NativeID) async throws -> PersonalContactReadResponse)?
    var onSave: ((PersonalContactSaveRequest) async throws -> PersonalContactSaveResponse)?
    var onUpdate: ((NativeID, PersonalContactUpdateRequest) async throws -> PersonalContactUpdateResponse)?
    var onRemove: ((NativeID, PersonalContactRemoveRequest) async throws -> PersonalContactRemoveResponse)?

    func listPersonalContacts() async throws -> PersonalContactsListResponse {
        guard let onList else { throw PersonalContactsWireError.unavailable }
        return try await onList()
    }

    func readPersonalContact(contactId: NativeID) async throws -> PersonalContactReadResponse {
        guard let onRead else { throw PersonalContactsWireError.unavailable }
        return try await onRead(contactId)
    }

    func savePersonalContact(_ request: PersonalContactSaveRequest) async throws -> PersonalContactSaveResponse {
        guard let onSave else { throw PersonalContactsWireError.unavailable }
        return try await onSave(request)
    }

    func updatePersonalContact(contactId: NativeID,
                               _ request: PersonalContactUpdateRequest) async throws -> PersonalContactUpdateResponse {
        guard let onUpdate else { throw PersonalContactsWireError.unavailable }
        return try await onUpdate(contactId, request)
    }

    func removePersonalContact(contactId: NativeID,
                               _ request: PersonalContactRemoveRequest) async throws -> PersonalContactRemoveResponse {
        guard let onRemove else { throw PersonalContactsWireError.unavailable }
        return try await onRemove(contactId, request)
    }
}
