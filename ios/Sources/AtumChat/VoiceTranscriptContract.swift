import Foundation

/// Frozen contract engine for `atum.voice-transcript/1` (`REQ-VOICE-CAPTURE-STREAMLINE-01` Wave V0/V2a).
///
/// Implements:
/// - strict v1 parsing of `io.atum.voice_transcript` payload, `m.room.message` (`m.notice`) content,
///   and full Matrix event envelopes matching `spec/voice-transcript/v1/contract.json`,
/// - fail-closed suppression of any event whose `content` object carries own key
///   `"io.atum.voice_transcript"` (including malformed or future `v > 1` payloads),
/// - deterministic winner selection (highest `origin_server_ts`, breaking ties by `event_id`
///   lexicographic descending in UTF-8 / Unicode code point order — never locale collation),
/// - timeline folding onto the referenced main-timeline `m.audio` / voice message row while
///   preserving literal plain text (never parsed as Markdown or HTML) and advancing read receipts
///   past suppressed notices.
public enum VoiceTranscriptContract {
    public static let contractID = "atum.voice-transcript"
    public static let version = 1
    public static let pack = "atum.voice-transcript/1"
    public static let pinnedSHA256 = "5a8d7349c1a7a4bc7de2a9b713b2526c143add0cb76b01c9894ca9cc800ad851"
    public static let contentKey = "io.atum.voice_transcript"
    public static let maxTextCodepoints = 32_000
    public static let maxBodyCodepoints = 1_000
    public static let maxOriginServerTS: Int64 = 9_007_199_254_740_991

    private static let forbiddenFields: Set<String> = [
        "m.new_content",
        "format",
        "formatted_body",
        "state_key",
        "accessToken",
        "access_token",
        "refreshToken",
        "refresh_token",
        "leaseToken",
        "private_key",
        "password",
    ]

    public struct WinnerResolution: Equatable, Sendable {
        public let winner: VoiceTranscriptNotice?
        public let suppressedEventIDs: [String]

        public init(winner: VoiceTranscriptNotice?, suppressedEventIDs: [String]) {
            self.winner = winner
            self.suppressedEventIDs = suppressedEventIDs
        }
    }

    // MARK: - Fail-Closed Suppression

    /// Returns true for ANY Matrix event whose `content` object has own key
    /// `"io.atum.voice_transcript"` — even if the payload is malformed, `null`,
    /// an unknown future version (`v > 1`), uses the wrong `msgtype` or `type`,
    /// carries `state_key`, or has an invalid `m.relates_to`.
    public static func shouldSuppress(eventObject: [String: Any]) -> Bool {
        guard let content = eventObject["content"] as? [String: Any] else { return false }
        return shouldSuppress(contentObject: content)
    }

    /// Returns true iff the `content` object has own key `"io.atum.voice_transcript"`.
    public static func shouldSuppress(contentObject: [String: Any]) -> Bool {
        contentObject.keys.contains(contentKey)
    }

    /// Returns true for ANY serialized Matrix event JSON whose `content` object
    /// has own key `"io.atum.voice_transcript"`.
    public static func shouldSuppress(json: String?) -> Bool {
        guard let json,
              let object = parseJSONObject(Data(json.utf8)) else { return false }
        return shouldSuppress(eventObject: object)
    }

    /// The SDK can expose the decrypted event in either representation.
    /// A malformed original still suppresses the event and cannot be repaired by an edit.
    public static func sidecarJSON(original: String?, latest: String?) -> String? {
        if shouldSuppress(json: original) { return original }
        if original != latest, shouldSuppress(json: latest) { return latest }
        return nil
    }

    // MARK: - Strict v1 Parsing

    public static func parsePayload(data: Data) -> VoiceTranscriptPayload? {
        guard let object = parseJSONObject(data) else { return nil }
        return parsePayload(object)
    }

    public static func parsePayload(_ object: [String: Any]) -> VoiceTranscriptPayload? {
        guard !containsForbiddenField(object) else { return nil }
        guard strictInteger(object["v"]) == version,
              let statusRaw = object["status"] as? String,
              let status = VoiceTranscriptStatus(rawValue: statusRaw) else {
            return nil
        }
        switch status {
        case .ready:
            guard Set(object.keys) == ["v", "status", "text"],
                  let text = object["text"] as? String,
                  isValidTranscriptText(text) else {
                return nil
            }
            return VoiceTranscriptPayload(version: version, state: .ready(text))
        case .empty:
            guard Set(object.keys) == ["v", "status"] else { return nil }
            return VoiceTranscriptPayload(version: version, state: .empty)
        case .failed:
            guard Set(object.keys) == ["v", "status"] else { return nil }
            return VoiceTranscriptPayload(version: version, state: .failed)
        }
    }

    public static func parseContent(data: Data) -> VoiceTranscriptContent? {
        guard let object = parseJSONObject(data) else { return nil }
        return parseContent(object)
    }

    public static func parseContent(_ object: [String: Any]) -> VoiceTranscriptContent? {
        guard !containsForbiddenField(object) else { return nil }
        guard object["msgtype"] as? String == "m.notice",
              let body = object["body"] as? String,
              isValidFallbackBody(body),
              let relation = object["m.relates_to"] as? [String: Any],
              Set(relation.keys) == ["rel_type", "event_id"],
              relation["rel_type"] as? String == "m.reference",
              let targetEventID = relation["event_id"] as? String,
              isEventID(targetEventID),
              let payloadObject = object[contentKey] as? [String: Any],
              let payload = parsePayload(payloadObject) else {
            return nil
        }
        return VoiceTranscriptContent(body: body, targetEventID: targetEventID, payload: payload)
    }

    public static func parseEvent(data: Data) -> VoiceTranscriptNotice? {
        guard let object = parseJSONObject(data) else { return nil }
        return parseEvent(object)
    }

    public static func parseEvent(
        json: String?,
        fallbackEventID: String? = nil,
        fallbackOriginServerTS: Int64? = nil
    ) -> VoiceTranscriptNotice? {
        guard let json,
              var object = parseJSONObject(Data(json.utf8)) else { return nil }
        // Only fill missing envelope fields from SDK metadata (e.g., decrypted inner JSON);
        // never override an explicitly present invalid field.
        if !object.keys.contains("event_id"), let fallbackEventID {
            object["event_id"] = fallbackEventID
        }
        if !object.keys.contains("origin_server_ts"), let fallbackOriginServerTS {
            object["origin_server_ts"] = NSNumber(value: fallbackOriginServerTS)
        }
        return parseEvent(object)
    }

    public static func parseEvent(_ object: [String: Any]) -> VoiceTranscriptNotice? {
        guard !containsForbiddenField(object) else { return nil }
        guard object["type"] as? String == "m.room.message",
              let eventID = object["event_id"] as? String,
              isEventID(eventID),
              let originServerTS = strictOriginServerTS(object["origin_server_ts"]),
              let contentObject = object["content"] as? [String: Any],
              let content = parseContent(contentObject) else {
            return nil
        }

        let roomID: String?
        if object.keys.contains("room_id") {
            guard let raw = object["room_id"] as? String, isRoomID(raw) else { return nil }
            roomID = raw
        } else {
            roomID = nil
        }

        let sender: String?
        if object.keys.contains("sender") {
            guard let raw = object["sender"] as? String, isUserID(raw) else { return nil }
            sender = raw
        } else {
            sender = nil
        }

        return VoiceTranscriptNotice(
            eventID: eventID,
            originServerTS: originServerTS,
            roomID: roomID,
            sender: sender,
            content: content
        )
    }

    // MARK: - Deterministic Winner Selection

    /// Returns true iff `candidate` strictly beats `current` under the frozen rule:
    /// highest `origin_server_ts`, breaking ties by `event_id` lexicographic descending
    /// in UTF-8 / Unicode code point order (never locale-dependent collation).
    public static func isBetterWinner(
        _ candidate: VoiceTranscriptNotice,
        than current: VoiceTranscriptNotice
    ) -> Bool {
        if candidate.originServerTS != current.originServerTS {
            return candidate.originServerTS > current.originServerTS
        }
        return current.eventID.utf8.lexicographicallyPrecedes(candidate.eventID.utf8)
    }

    /// Selects the winning valid v1 transcript notice for `targetEventID`.
    public static func selectWinner(
        for targetEventID: String,
        from notices: [VoiceTranscriptNotice]
    ) -> VoiceTranscriptNotice? {
        var winner: VoiceTranscriptNotice?
        for notice in notices where notice.targetEventID == targetEventID {
            if let current = winner {
                if isBetterWinner(notice, than: current) {
                    winner = notice
                }
            } else {
                winner = notice
            }
        }
        return winner
    }

    /// Resolves the winning valid v1 transcript notice for every referenced target event ID.
    public static func resolveByTarget(
        from notices: [VoiceTranscriptNotice]
    ) -> [String: VoiceTranscriptNotice] {
        var winners = [String: VoiceTranscriptNotice]()
        for notice in notices {
            if let current = winners[notice.targetEventID] {
                if isBetterWinner(notice, than: current) {
                    winners[notice.targetEventID] = notice
                }
            } else {
                winners[notice.targetEventID] = notice
            }
        }
        return winners
    }

    /// Evaluates raw candidate events for `targetEventID`, returning both the
    /// deterministic winner (ignoring malformed / unknown-version candidates)
    /// and every fail-closed suppressed event ID in input order.
    public static func evaluate(
        targetEventID: String,
        rawEvents: [[String: Any]]
    ) -> WinnerResolution {
        var suppressedEventIDs = [String]()
        var validNotices = [VoiceTranscriptNotice]()
        for event in rawEvents {
            if shouldSuppress(eventObject: event),
               let eventID = event["event_id"] as? String,
               isEventID(eventID) {
                suppressedEventIDs.append(eventID)
            }
            if let parsed = parseEvent(event), parsed.targetEventID == targetEventID {
                validNotices.append(parsed)
            }
        }
        return WinnerResolution(
            winner: selectWinner(for: targetEventID, from: validNotices),
            suppressedEventIDs: suppressedEventIDs
        )
    }

    // MARK: - Timeline Folding

    /// Attaches winning `VoiceTranscriptState` values onto referenced main-timeline
    /// `m.audio` / voice message rows and suppresses every voice-transcript sidecar
    /// item (valid, malformed, or unknown future version) from visible chat rows.
    ///
    /// Preserves read-receipt advancement by recording each suppressed notice's
    /// event ID on the preceding visible event row's `foldedNoticeEventID` when
    /// newer than any already-recorded notice.
    public static func fold(_ items: [ChatItem], allBufferItems: [ChatItem]? = nil) -> [ChatItem] {
        let source = allBufferItems ?? items
        let hasAnyVoiceTranscriptItem = source.contains {
            $0.isSuppressedVoiceTranscript || $0.voiceTranscriptNotice != nil
        }
        guard hasAnyVoiceTranscriptItem else { return items }

        let winners = resolveByTarget(from: source.compactMap(\.voiceTranscriptNotice))
        var folded = [ChatItem]()
        folded.reserveCapacity(items.count)

        for item in items {
            if item.isSuppressedVoiceTranscript || item.voiceTranscriptNotice != nil {
                if let eventID = item.eventID,
                   let hostIndex = folded.lastIndex(where: { $0.kind.isEventContent && $0.kind != .roomState }) {
                    folded[hostIndex].foldedNoticeEventID = eventID
                }
                continue
            }
            var next = item
            if next.threadRoot == nil,
               next.isAudioMessage,
               let eventID = next.eventID,
               let winner = winners[eventID] {
                next.voiceTranscript = winner.state
            }
            folded.append(next)
        }
        return folded
    }

    // MARK: - Field Validators

    public static func isEventID(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard (2...1_024).contains(bytes.count), bytes.first == 0x24 else { return false } // '$'
        return bytes.dropFirst().allSatisfy { (0x21...0x7E).contains($0) }
    }

    public static func isRoomID(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard (2...1_024).contains(bytes.count), bytes.first == 0x21 else { return false } // '!'
        return bytes.dropFirst().allSatisfy { (0x21...0x7E).contains($0) }
    }

    public static func isUserID(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard (3...1_024).contains(bytes.count), bytes.first == 0x40 else { return false } // '@'
        let tail = bytes.dropFirst()
        guard tail.allSatisfy({ (0x21...0x7E).contains($0) }),
              let colon = tail.firstIndex(of: 0x3A) else { return false } // ':'
        let localpartCount = tail.distance(from: tail.startIndex, to: colon)
        let serverCount = tail.distance(from: tail.index(after: colon), to: tail.endIndex)
        return localpartCount >= 1 && serverCount >= 1
    }

    public static func isValidFallbackBody(_ value: String) -> Bool {
        let count = value.unicodeScalars.count
        guard (1...maxBodyCodepoints).contains(count) else { return false }
        return value.unicodeScalars.contains { !ChatSubscriptionFallback.isECMAScriptWhitespace($0) }
    }

    public static func isValidTranscriptText(_ value: String) -> Bool {
        let count = value.unicodeScalars.count
        guard (1...maxTextCodepoints).contains(count) else { return false }
        return value.unicodeScalars.contains { !ChatSubscriptionFallback.isECMAScriptWhitespace($0) }
    }

    private static func parseJSONObject(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func containsForbiddenField(_ value: Any) -> Bool {
        if let dict = value as? [String: Any] {
            for (key, nested) in dict {
                if forbiddenFields.contains(key) { return true }
                if containsForbiddenField(nested) { return true }
            }
            return false
        }
        if let array = value as? [Any] {
            return array.contains(where: containsForbiddenField)
        }
        return false
    }

    private static func strictInteger(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let objCType = String(cString: number.objCType)
        if objCType == "d" || objCType == "f" { return nil }
        return Int(exactly: number.int64Value)
    }

    private static func strictOriginServerTS(_ value: Any?) -> Int64? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let objCType = String(cString: number.objCType)
        if objCType == "d" || objCType == "f" { return nil }
        let raw = number.int64Value
        guard (0...maxOriginServerTS).contains(raw) else { return nil }
        return raw
    }
}

public enum VoiceTranscriptStatus: String, Codable, Equatable, Hashable, Sendable {
    case ready
    case empty
    case failed
}

/// Resolved transcript state attached to a main-timeline `m.audio` / voice message row.
/// `.ready` carries literal plain text only (NEVER interpret as Markdown or HTML).
public enum VoiceTranscriptState: Equatable, Hashable, Sendable {
    case ready(String)
    case empty
    case failed

    public var status: VoiceTranscriptStatus {
        switch self {
        case .ready: .ready
        case .empty: .empty
        case .failed: .failed
        }
    }

    /// Literal plain text when `.ready`, else `nil`.
    public var plainText: String? {
        if case let .ready(text) = self { return text }
        return nil
    }
}

public struct VoiceTranscriptPayload: Equatable, Hashable, Sendable {
    public let version: Int
    public let state: VoiceTranscriptState

    public init(version: Int, state: VoiceTranscriptState) {
        self.version = version
        self.state = state
    }
}

public struct VoiceTranscriptContent: Equatable, Hashable, Sendable {
    public let body: String
    public let targetEventID: String
    public let payload: VoiceTranscriptPayload

    public init(body: String, targetEventID: String, payload: VoiceTranscriptPayload) {
        self.body = body
        self.targetEventID = targetEventID
        self.payload = payload
    }
}

public struct VoiceTranscriptNotice: Equatable, Hashable, Sendable {
    public let eventID: String
    public let originServerTS: Int64
    public let roomID: String?
    public let sender: String?
    public let content: VoiceTranscriptContent

    public var targetEventID: String { content.targetEventID }
    public var state: VoiceTranscriptState { content.payload.state }

    public init(
        eventID: String,
        originServerTS: Int64,
        roomID: String? = nil,
        sender: String? = nil,
        content: VoiceTranscriptContent
    ) {
        self.eventID = eventID
        self.originServerTS = originServerTS
        self.roomID = roomID
        self.sender = sender
        self.content = content
    }
}

/// Quiet muted caption copy for `.failed` inline voice-bubble transcripts
/// (`REQ-VOICE-CAPTURE-STREAMLINE-01` Wave V2a/V2b).
///
/// PENDING-COPY: proposed export key `src.matrix.voice-note.copy.copies.transcriptUnavailable`.
/// Views check the pinned design export first and fall back to this 5-locale table so
/// the next reviewed export replaces it with no wording change.
public enum VoiceTranscriptPendingCopy {
    public enum Key: String, CaseIterable, Sendable {
        case transcriptUnavailable

        public static let namespace = VoiceNotePresentation.Copy.prefix
        public var exportKey: String { Self.namespace + rawValue }
    }

    public static let locales = ["en", "vi", "ja", "zh", "zh-Hant"]

    public static func text(_ key: Key, locale: String) -> String {
        tables[PhoneApprovalPendingCopy.normalized(locale)]?[key]
            ?? tables["en"]?[key]
            ?? key.rawValue
    }

    static let tables: [String: [Key: String]] = [
        "en": [
            .transcriptUnavailable: "Transcript unavailable",
        ],
        "vi": [
            .transcriptUnavailable: "Không có bản chép lời",
        ],
        "ja": [
            .transcriptUnavailable: "文字起こしを利用できません",
        ],
        "zh": [
            .transcriptUnavailable: "无法获取转写内容",
        ],
        "zh-Hant": [
            .transcriptUnavailable: "無法取得逐字稿",
        ],
    ]
}
