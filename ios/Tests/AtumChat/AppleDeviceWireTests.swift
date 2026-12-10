import XCTest
@testable import AtumChat

/// Audit F4 §2.3: the six to-device event types, the closed operation map,
/// exact keys, bounds, and the 64 KiB response cap.
final class AppleDeviceWireTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_796_000_000)

    private func request(op: String, args: String, effect: String? = "\"fx-1\"", extra: String = "") -> String {
        let effectField = effect.map { "\"effect_id\":\($0)," } ?? ""
        return """
        {"v":1,"id":"rq-1",\(effectField)"op":"\(op)","args":\(args),"room_id":"!room:atum.chat",\
        "owner_event_id":"$owner","nonce":"n0nce","expires_at":1796000600000\(extra)}
        """
    }

    private func assertWireError(_ expected: AppleDeviceWireError, _ body: () throws -> Any,
                                 file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try body(), file: file, line: line) { error in
            XCTAssertEqual(error as? AppleDeviceWireError, expected, file: file, line: line)
        }
    }

    // MARK: Round trips

    func testOriginRoundTripsWithSourcesInCanonicalOrder() throws {
        let hint = AppleOriginHint(roomID: "!r:atum.chat", eventID: "$e", deviceID: "PHONEA", nonce: "abc",
                                   sources: [.contacts, .calendar])
        XCTAssertEqual(hint.sources, [.calendar, .contacts])
        XCTAssertEqual(hint.contentJSON, """
        {"apple":["calendar","contacts"],"apple_capable":true,"device_id":"PHONEA","event_id":"$e","fg":true,\
        "nonce":"abc","room_id":"!r:atum.chat","v":1}
        """)
        XCTAssertEqual(try AppleOriginHint.parse(hint.contentJSON), hint)
    }

    func testOriginWithEverySourceOffStillCarriesAppleCapableAndAnEmptyList() throws {
        let hint = AppleOriginHint(roomID: "!r:atum.chat", eventID: "$e", deviceID: "PHONEA", nonce: "abc", sources: [])
        XCTAssertTrue(hint.contentJSON.contains("\"apple\":[]"))
        XCTAssertTrue(hint.contentJSON.contains("\"apple_capable\":true"))
        XCTAssertEqual(try AppleOriginHint.parse(hint.contentJSON).sources, [])
    }

    func testOriginRefusesFalseCapabilityDuplicateOrUnknownSourcesAndNumericFlags() {
        let base = #"{"v":1,"room_id":"!r:x","event_id":"$e","device_id":"D","nonce":"n","apple_capable":true,"apple":[],"fg":true}"#
        assertWireError(.invalidField("apple_capable")) {
            try AppleOriginHint.parse(base.replacingOccurrences(of: "\"apple_capable\":true", with: "\"apple_capable\":false"))
        }
        assertWireError(.invalidField("apple")) {
            try AppleOriginHint.parse(base.replacingOccurrences(of: "\"apple\":[]", with: #""apple":["calendar","calendar"]"#))
        }
        assertWireError(.invalidField("apple")) {
            try AppleOriginHint.parse(base.replacingOccurrences(of: "\"apple\":[]", with: #""apple":["notes"]"#))
        }
        assertWireError(.invalidField("fg")) {
            try AppleOriginHint.parse(base.replacingOccurrences(of: "\"fg\":true", with: "\"fg\":1"))
        }
        assertWireError(.invalidField("room_id")) {
            try AppleOriginHint.parse(base.replacingOccurrences(of: "!r:x", with: "r:x"))
        }
    }

    func testEveryOperationRoundTrips() throws {
        let end = start.addingTimeInterval(3_600)
        let all: [AppleDeviceArgs] = [
            .calendarEvents(start: start, end: end, limit: 20),
            .calendarCreate(.init(title: "Dentist", start: start, end: end, allDay: false, location: "Q1",
                                  notes: "Bring card", externalContentReadInTurn: false)),
            .remindersList(scope: .due, days: 7, limit: 50),
            .remindersList(scope: .open, days: nil, limit: 10),
            .remindersCreate(.init(title: "Call mum", due: .date(AppleLocalDate(year: 2026, month: 12, day: 24)!),
                                   notes: nil, repeatRule: .weekly, externalContentReadInTurn: true)),
            .remindersCreate(.init(title: "Pay rent", due: .timed(start), externalContentReadInTurn: false)),
            .remindersComplete(reminderID: "x-apple-reminder://1", externalContentReadInTurn: false),
            .contactsSearch(query: "Linh", limit: 5),
            .status
        ]
        XCTAssertEqual(Set(all.map(\.operation)), Set(AppleDeviceOperation.allCases))
        for args in all {
            let original = AppleDeviceRequest(id: "rq-\(args.operation.rawValue)",
                                              effectID: args.operation.isWrite ? "fx-1" : nil, args: args,
                                              roomID: "!room:atum.chat", ownerEventID: "$owner", nonce: "n0nce",
                                              expiresAtMillis: 1_796_000_600_000)
            XCTAssertEqual(try AppleDeviceRequest.parse(original.contentJSON), original, args.operation.rawValue)
        }
    }

    func testProgressPresenceCancelAndResponseRoundTrip() throws {
        for waiting in AppleDeviceProgress.Waiting.allCases {
            let progress = AppleDeviceProgress(id: "rq-1", waiting: waiting)
            XCTAssertEqual(try AppleDeviceProgress.parse(progress.contentJSON), progress)
        }
        let presence = AppleDevicePresence(deviceID: "PHONEA")
        XCTAssertEqual(presence.contentJSON, #"{"device_id":"PHONEA","state":"background","v":1}"#)
        XCTAssertEqual(try AppleDevicePresence.parse(presence.contentJSON), presence)
        let cancel = AppleDeviceCancel(id: "rq-1")
        XCTAssertEqual(try AppleDeviceCancel.parse(cancel.contentJSON), cancel)
        for status in AppleDeviceStatus.allCases {
            let response = AppleDeviceResponse(id: "rq-1", effectID: "fx-1", status: status,
                                               result: .object(["id": .string("E1"), "more": .bool(false)]))
            XCTAssertEqual(try AppleDeviceResponse.parse(response.contentJSON), response, status.rawValue)
        }
    }

    func testStatusVocabularyIsExact() {
        XCTAssertEqual(AppleDeviceStatus.allCases.map(\.rawValue),
                       ["ok", "source_off", "needs_permission", "phone_not_open", "outcome_unknown", "cancelled",
                        "confirm_required", "limit_reached", "unavailable", "conflict"])
    }

    func testEventTypesAreExact() {
        XCTAssertEqual(AppleDeviceWire.EventType.allCases.map(\.rawValue),
                       ["io.atum.origin", "io.atum.device.request", "io.atum.device.progress",
                        "io.atum.device.response", "io.atum.device.presence", "io.atum.device.cancel"])
    }

    // MARK: Refusals

    func testUnknownOperationIsRefusedNeverMappedToANeighbour() {
        assertWireError(.unknownOperation) { try AppleDeviceRequest.parse(self.request(op: "calendar.update", args: "{}")) }
        assertWireError(.unknownOperation) { try AppleDeviceRequest.parse(self.request(op: "location", args: "{}")) }
        assertWireError(.unknownOperation) { try AppleDeviceRequest.parse(self.request(op: "notes.search", args: "{}")) }
    }

    func testUnknownKeysAreRejectedAtTheTopAndInsideArgs() {
        assertWireError(.unknownKey("reply_to")) {
            try AppleDeviceRequest.parse(self.request(op: "status", args: "{}", extra: #","reply_to":"x""#))
        }
        assertWireError(.unknownKey("calendar")) {
            try AppleDeviceRequest.parse(self.request(op: "calendar.events",
                args: #"{"start":"2026-12-10T09:00:00+07:00","end":"2026-12-11T09:00:00+07:00","calendar":"Work"}"#))
        }
        assertWireError(.unknownKey("x")) { try AppleDeviceRequest.parse(self.request(op: "status", args: #"{"x":1}"#)) }
        assertWireError(.unknownKey("extra")) { try AppleDeviceCancel.parse(#"{"v":1,"id":"a","extra":true}"#) }
        assertWireError(.unknownKey("state2")) {
            try AppleDevicePresence.parse(#"{"v":1,"device_id":"D","state":"background","state2":1}"#)
        }
    }

    func testWrongOrMissingVersionIsRejected() {
        assertWireError(.wrongVersion) { try AppleDeviceCancel.parse(#"{"v":2,"id":"a"}"#) }
        assertWireError(.wrongVersion) { try AppleDeviceCancel.parse(#"{"v":"1","id":"a"}"#) }
        assertWireError(.wrongVersion) { try AppleDeviceCancel.parse(#"{"v":true,"id":"a"}"#) }
        assertWireError(.missingField("v")) { try AppleDeviceCancel.parse(#"{"id":"a"}"#) }
    }

    func testMissingFieldsAndNonObjectsAreRejected() {
        assertWireError(.missingField("nonce")) {
            try AppleDeviceRequest.parse(self.request(op: "status", args: "{}").replacingOccurrences(of: #","nonce":"n0nce""#, with: ""))
        }
        assertWireError(.notJSONObject) { try AppleDeviceCancel.parse("[1]") }
        assertWireError(.notJSONObject) { try AppleDeviceCancel.parse("not json") }
        assertWireError(.invalidField("id")) { try AppleDeviceCancel.parse(#"{"v":1,"id":""}"#) }
        assertWireError(.invalidField("args")) { try AppleDeviceRequest.parse(self.request(op: "status", args: "[]")) }
    }

    func testWritesNeedANonEmptyEffectIDAndTheExternalContentFlag() {
        let complete = #"{"id":"R1","external_content_read_in_turn":false}"#
        assertWireError(.missingField("effect_id")) {
            try AppleDeviceRequest.parse(self.request(op: "reminders.complete", args: complete, effect: nil))
        }
        assertWireError(.missingField("effect_id")) {
            try AppleDeviceRequest.parse(self.request(op: "reminders.complete", args: complete, effect: "null"))
        }
        assertWireError(.invalidField("effect_id")) {
            try AppleDeviceRequest.parse(self.request(op: "reminders.complete", args: complete, effect: "\"\""))
        }
        assertWireError(.missingField("external_content_read_in_turn")) {
            try AppleDeviceRequest.parse(self.request(op: "reminders.create", args: #"{"title":"Milk"}"#))
        }
        XCTAssertNoThrow(try AppleDeviceRequest.parse(self.request(op: "status", args: "{}", effect: nil)),
                         "a read may omit effect_id")
    }

    func testReminderCompletionTakesExactlyOneID() {
        assertWireError(.unknownKey("ids")) {
            try AppleDeviceRequest.parse(self.request(op: "reminders.complete",
                args: #"{"id":"R1","ids":["R2","R3","R4"],"external_content_read_in_turn":false}"#))
        }
        assertWireError(.invalidField("id")) {
            try AppleDeviceRequest.parse(self.request(op: "reminders.complete",
                args: #"{"id":["R1"],"external_content_read_in_turn":false}"#))
        }
    }

    func testReadBounds() throws {
        func events(_ start: String, _ end: String, limit: String = "") -> String {
            let limitField = limit.isEmpty ? "" : #","limit":\#(limit)"#
            return self.request(op: "calendar.events", args: #"{"start":"\#(start)","end":"\#(end)"\#(limitField)}"#)
        }
        XCTAssertNoThrow(try AppleDeviceRequest.parse(events("2026-12-01T00:00:00+07:00", "2027-01-01T00:00:00+07:00")))
        assertWireError(.invalidField("end")) {
            try AppleDeviceRequest.parse(events("2026-12-01T00:00:00+07:00", "2027-01-01T00:00:01+07:00"))
        }
        assertWireError(.invalidField("end")) {
            try AppleDeviceRequest.parse(events("2026-12-02T00:00:00Z", "2026-12-01T00:00:00Z"))
        }
        assertWireError(.invalidField("start")) { try AppleDeviceRequest.parse(events("2026-12-01T00:00:00", "2026-12-02T00:00:00Z")) }
        assertWireError(.invalidField("limit")) { try AppleDeviceRequest.parse(events("2026-12-01T00:00:00Z", "2026-12-02T00:00:00Z", limit: "51")) }
        assertWireError(.invalidField("limit")) { try AppleDeviceRequest.parse(events("2026-12-01T00:00:00Z", "2026-12-02T00:00:00Z", limit: "0")) }
        XCTAssertEqual(try AppleDeviceRequest.parse(events("2026-12-01T00:00:00.250Z", "2026-12-02T00:00:00Z")).args,
                       .calendarEvents(start: AppleWireTime.instant("2026-12-01T00:00:00.250Z")!,
                                       end: AppleWireTime.instant("2026-12-02T00:00:00Z")!, limit: 50))
        let fractional = try AppleDeviceRequest.parse(events("2026-12-01T00:00:00.250Z", "2026-12-02T07:00:00.125+07:00"))
        XCTAssertTrue(fractional.contentJSON.contains(#""start":"2026-12-01T00:00:00.250Z""#),
                      "fractional seconds survive the canonical encode (Sol R1 P2 #1)")
        XCTAssertTrue(fractional.contentJSON.contains(#""end":"2026-12-02T00:00:00.125Z""#))
        XCTAssertEqual(try AppleDeviceRequest.parse(fractional.contentJSON), fractional, "lossless round trip")

        assertWireError(.invalidField("days")) {
            try AppleDeviceRequest.parse(self.request(op: "reminders.list", args: #"{"scope":"due","days":31}"#))
        }
        assertWireError(.invalidField("scope")) {
            try AppleDeviceRequest.parse(self.request(op: "reminders.list", args: #"{"scope":"all"}"#))
        }
        assertWireError(.invalidField("query")) {
            try AppleDeviceRequest.parse(self.request(op: "contacts.search", args: #"{"query":"  L  "}"#))
        }
        let longQuery = String(repeating: "a", count: 81)
        assertWireError(.invalidField("query")) {
            try AppleDeviceRequest.parse(self.request(op: "contacts.search", args: #"{"query":"\#(longQuery)"}"#))
        }
        assertWireError(.invalidField("limit")) {
            try AppleDeviceRequest.parse(self.request(op: "contacts.search", args: #"{"query":"Linh","limit":11}"#))
        }
        XCTAssertEqual(try AppleDeviceRequest.parse(self.request(op: "contacts.search", args: #"{"query":" Linh "}"#)).args,
                       .contactsSearch(query: "Linh", limit: 10))
    }

    func testWriteBounds() {
        let flag = #""external_content_read_in_turn":false"#
        assertWireError(.invalidField("title")) {
            try AppleDeviceRequest.parse(self.request(op: "reminders.create", args: #"{"title":"   ",\#(flag)}"#))
        }
        let longTitle = String(repeating: "t", count: 201)
        assertWireError(.invalidField("title")) {
            try AppleDeviceRequest.parse(self.request(op: "reminders.create", args: #"{"title":"\#(longTitle)",\#(flag)}"#))
        }
        assertWireError(.invalidField("due")) {
            try AppleDeviceRequest.parse(self.request(op: "reminders.create", args: #"{"title":"A","due":"2026-02-30",\#(flag)}"#))
        }
        assertWireError(.invalidField("repeat")) {
            try AppleDeviceRequest.parse(self.request(op: "reminders.create", args: #"{"title":"A","repeat":"hourly",\#(flag)}"#))
        }
        assertWireError(.invalidField("external_content_read_in_turn")) {
            try AppleDeviceRequest.parse(self.request(op: "reminders.create",
                args: #"{"title":"A","external_content_read_in_turn":"no"}"#))
        }
        assertWireError(.invalidField("end")) {
            try AppleDeviceRequest.parse(self.request(op: "calendar.create",
                args: #"{"title":"A","start":"2026-12-02T10:00:00Z","end":"2026-12-02T09:00:00Z",\#(flag)}"#))
        }
    }

    func testInboundPayloadsOver4KiBAreRefused() {
        let padding = String(repeating: "a", count: AppleDeviceWire.inboundByteCap)
        assertWireError(.tooLarge) { try AppleDeviceCancel.parse(#"{"v":1,"id":"\#(padding)"}"#) }
    }

    // MARK: 64 KiB response cap

    func testOversizeResponseBecomesUnavailableWithNoPartialContent() throws {
        let secret = String(repeating: "S", count: AppleDeviceWire.responseByteCap)
        let response = AppleDeviceResponse(id: "rq-1", effectID: "fx-1", status: .ok,
                                           result: .object(["notes": .string(secret)]))
        let sent = response.contentJSON
        XCTAssertLessThanOrEqual(sent.utf8.count, AppleDeviceWire.responseByteCap)
        XCTAssertFalse(sent.contains("SSSS"))
        XCTAssertEqual(try AppleDeviceResponse.parse(sent),
                       AppleDeviceResponse(id: "rq-1", effectID: "fx-1", status: .unavailable))
    }

    func testAResponseAtExactlyTheCapIsKept() throws {
        let empty = AppleDeviceResponse(id: "rq-1", status: .ok, result: .object(["p": .string("")])).contentJSON
        let fill = String(repeating: "x", count: AppleDeviceWire.responseByteCap - empty.utf8.count)
        let response = AppleDeviceResponse(id: "rq-1", status: .ok, result: .object(["p": .string(fill)]))
        XCTAssertEqual(response.contentJSON.utf8.count, AppleDeviceWire.responseByteCap)
        XCTAssertEqual(try AppleDeviceResponse.parse(response.contentJSON).status, .ok)
        let over = AppleDeviceResponse(id: "rq-1", status: .ok, result: .object(["p": .string(fill + "x")]))
        XCTAssertEqual(try AppleDeviceResponse.parse(over.contentJSON).status, .unavailable)
    }

    func testAResultTravelsOnlyWithOK() throws {
        let refused = AppleDeviceResponse(id: "rq-1", status: .sourceOff, result: .object(["a": .integer(1)]))
        XCTAssertNil(refused.result)
        XCTAssertFalse(refused.contentJSON.contains("result"))
        XCTAssertThrowsError(try AppleDeviceResponse.parse(#"{"v":1,"id":"a","status":"cancelled","result":{}}"#))
        XCTAssertThrowsError(try AppleDeviceResponse.parse(#"{"v":1,"id":"a","status":"ok","result":[1]}"#))
        XCTAssertThrowsError(try AppleDeviceResponse.parse(#"{"v":1,"id":"a","status":"added"}"#))
    }

    func testNonceIsSixtyFourFreshHexCharacters() {
        let first = AppleOriginHint.newNonce(), second = AppleOriginHint.newNonce()
        XCTAssertEqual(first.count, 64)
        XCTAssertTrue(first.allSatisfy(\.isHexDigit))
        XCTAssertNotEqual(first, second)
    }

    func testWireTimeWritesWholeSecondsBareAndSubSecondsAsMilliseconds() {
        let whole = Date(timeIntervalSince1970: 1_796_000_000)
        XCTAssertEqual(AppleWireTime.string(whole), "2026-11-30T00:53:20Z")
        XCTAssertEqual(AppleWireTime.string(whole.addingTimeInterval(0.5)), "2026-11-30T00:53:20.500Z")
        XCTAssertEqual(AppleWireTime.string(whole.addingTimeInterval(0.001)), "2026-11-30T00:53:20.001Z")
        XCTAssertEqual(AppleWireTime.string(whole.addingTimeInterval(0.9996)), "2026-11-30T00:53:21Z",
                       "rounded to the millisecond the parser keeps")
        for text in ["2026-11-30T00:53:20.123Z", "2026-11-30T00:53:20.999Z", "2026-11-30T00:53:20Z"] {
            XCTAssertEqual(AppleWireTime.string(AppleWireTime.instant(text)!), text)
        }
        XCTAssertEqual(AppleWireTime.instant(AppleWireTime.string(whole.addingTimeInterval(0.25))),
                       whole.addingTimeInterval(0.25))
    }
}
