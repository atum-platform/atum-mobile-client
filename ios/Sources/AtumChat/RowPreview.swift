import Foundation

/// A Home-row preview without display copy (S2 §3.2.2). The screen resolves
/// `Value` and `Prefix` through the generated copy catalog.
public enum RowPreview {
    public enum Prefix: Equatable, Codable, Sendable {
        case none
        case currentUser
        case sender(String)
    }

    public enum Value: Equatable, Codable, Sendable {
        case text(String)
        case photo
        case video
        case audio
        case file(name: String?)
        case sticker
        case redacted
        case waitingForDecryption
        case invitation
        case appNotice(String)
        case empty
    }

    public enum SendState: Equatable, Codable, Sendable { case sent, sending, cannotBeSent }

    public struct Display: Equatable, Codable, Sendable {
        public var prefix: Prefix
        public var value: Value
        public var sendState: SendState

        public init(prefix: Prefix, value: Value, sendState: SendState) {
            self.prefix = prefix
            self.value = value
            self.sendState = sendState
        }
    }

    /// A delivery-outcome notice is never a chat's preview. The app bots post
    /// the uncertain-delivery copy as an `m.notice` (usually two lines,
    /// Vietnamese and English) that names support; the row keeps the last real
    /// message instead so a person never reads a delivery warning as if
    /// someone had said it.
    public static func suppressesPreview(body: String, isOwn: Bool,
                                         isNotice: Bool = false) -> Bool {
        guard !isOwn else { return false }
        let lines = body.split(separator: "\n", omittingEmptySubsequences: false)
        guard isNotice || lines.count == 2 else { return false }
        return lines.contains {
            $0.localizedCaseInsensitiveContains("support@atumplatform.com")
        }
    }

    public enum Content: Equatable, Sendable {
        case text(String)
        case image
        case video
        case audio
        case file(name: String?)
        case sticker
        case redacted
        case undecryptable
        /// A bot notice may carry exactly two localized lines; only the line
        /// matching the phone language is shown.
        case appNotice([LocalizedLine])
        case none
    }

    /// The roster source's preview before locale and room presentation.
    public struct LatestEvent: Equatable, Sendable {
        public struct Candidate: Sendable {
            let entry: RosterPreview.Entry
            var preview: LatestEvent { entry.preview }
            let redactedJSON: String?
            /// An agent-turns/1.7 fallback notice (`ChatSubscriptionFallback.parse`
            /// accepted its raw content) or a Work consent notice
            /// (`WorkConsentPrompt.parse`) or a Mac companion notice
            /// (`MacCompanionBridgePrompt.parse`): never a row in the chat, so never
            /// the roster's second line either.
            let fallbackNotice: Bool
            let workProtocolHidden: Bool
            let voiceTranscriptHidden: Bool
            let isLocalEcho: Bool

            public init(preview: LatestEvent, redactedJSON: String?, fallbackNotice: Bool = false,
                        workProtocolHidden: Bool = false, voiceTranscriptHidden: Bool = false,
                        backingEventIDs: Set<String> = [],
                        isLocalEcho: Bool = false) {
                entry = .init(preview, backingEventIDs: backingEventIDs, isLocalEcho: isLocalEcho)
                self.redactedJSON = redactedJSON
                self.fallbackNotice = fallbackNotice
                self.workProtocolHidden = workProtocolHidden
                self.voiceTranscriptHidden = voiceTranscriptHidden
                self.isLocalEcho = isLocalEcho
            }

            public init(preview: LatestEvent, originalJSON: String?, backingEventIDs: Set<String>,
                        isLocalEcho: Bool = false) {
                self.init(preview: preview,
                          redactedJSON: preview.content == .redacted ? originalJSON : nil,
                          fallbackNotice: preview.mayBeFallbackNotice
                              && (ChatSubscriptionFallback.parse(json: originalJSON) != nil
                                  || WorkConsentPrompt.parse(json: originalJSON) != nil
                                  || MacCompanionBridgePrompt.parse(json: originalJSON) != nil),
                          workProtocolHidden: WorkProtocolFilter.isHiddenLearningEvent(json: originalJSON)
                              || WorkProtocolFilter.isHiddenFirstRunGreetingSeed(json: originalJSON,
                                                                                 isOwn: preview.isOwn),
                          voiceTranscriptHidden: WorkProtocolFilter.isHiddenVoiceTranscriptEvent(json: originalJSON),
                          backingEventIDs: backingEventIDs, isLocalEcho: isLocalEcho)
            }

            var clearedWorkingLine: Bool {
                guard preview.content == .redacted, let sender = preview.senderID else { return false }
                return ClearedWorkingLine.matches(json: redactedJSON, originalSender: sender)
            }

            /// Hidden from the transcript: the roster steps back past it.
            var hiddenFromTranscript: Bool {
                clearedWorkingLine || fallbackNotice || workProtocolHidden || voiceTranscriptHidden
                    || preview.isHiddenFirstRunGreetingSeed
            }

            var isDisplayable: Bool { !hiddenFromTranscript && preview.isDisplayable }
        }

        /// Someone else's notice with an empty body: only the cached timeline's
        /// raw content can tell whether it is a fallback notice.
        public var mayBeFallbackNotice: Bool { !isOwn && isNotice && content == .text("") }

        public let text: String?
        public let content: Content
        public let senderID: String?
        public let senderName: String?
        public let isOwn: Bool
        public let isNotice: Bool
        public let isTextMessage: Bool
        public let sendState: SendState
        public let timestamp: UInt64?

        public init(text: String? = nil, content: Content = .none,
                    senderID: String? = nil, senderName: String? = nil,
                    isOwn: Bool = false, isNotice: Bool = false,
                    isTextMessage: Bool = true,
                    sendState: SendState = .sent, timestamp: UInt64? = nil) {
            self.text = text
            self.content = content
            self.senderID = senderID
            self.senderName = senderName
            self.isOwn = isOwn
            self.isNotice = isNotice
            self.isTextMessage = isTextMessage
            self.sendState = sendState
            self.timestamp = timestamp
        }

        var isHiddenFirstRunGreetingSeed: Bool {
            guard isOwn, !isNotice, isTextMessage, case let .text(body) = content else { return false }
            return WorkProtocolFilter.isFirstRunGreetingSeed(body)
        }

        var isDisplayable: Bool {
            switch content {
            case .none, .redacted: return false
            case let .text(body):
                return !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && !RowPreview.suppressesPreview(body: body, isOwn: isOwn, isNotice: isNotice)
                    && !isHiddenFirstRunGreetingSeed
            default: return true
            }
        }

        /// Match the SDK's summary against its cached timeline before walking
        /// back. An ordinary deletion or a missing redaction keeps its preview.
        /// Hidden fallback notices, learning events and first-run seeds use the
        /// same walkback.
        public func replacingClearedWorkingLine(in cached: [Candidate]) -> Self {
            guard let index = cached.lastIndex(where: {
                $0.preview.content == content && $0.preview.timestamp == timestamp
                    && $0.preview.senderID == senderID && $0.preview.isOwn == isOwn
            }), cached[index].hiddenFromTranscript else {
                return isHiddenFirstRunGreetingSeed ? Self() : self
            }

            for candidate in cached[..<index].reversed() where !candidate.hiddenFromTranscript {
                let preview = candidate.preview
                if preview.content == .none { continue }
                if case let .text(body) = preview.content, body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || RowPreview.suppressesPreview(body: body, isOwn: preview.isOwn, isNotice: preview.isNotice) {
                    continue
                }
                return preview
            }
            return Self()
        }
    }

    public struct LocalizedLine: Equatable, Sendable {
        public var localeIdentifier: String
        public var text: String

        public init(localeIdentifier: String, text: String) {
            self.localeIdentifier = localeIdentifier
            self.text = text
        }
    }

    public struct Event: Equatable, Sendable {
        public var content: Content
        public var isOwn: Bool
        public var senderName: String?
        public var roomKind: RoomKind
        public var isInvitation: Bool
        public var sendState: SendState

        public init(content: Content, isOwn: Bool = false, senderName: String? = nil,
                    roomKind: RoomKind, isInvitation: Bool = false, sendState: SendState = .sent) {
            self.content = content
            self.isOwn = isOwn
            self.senderName = senderName
            self.roomKind = roomKind
            self.isInvitation = isInvitation
            self.sendState = sendState
        }
    }

    public static func display(for event: Event, locale: Locale) -> Display {
        if event.isInvitation { return Display(prefix: .none, value: .invitation, sendState: .sent) }
        if case let .text(body) = event.content,
           WorkProtocolFilter.isHiddenFirstRunGreetingSeed(body: body, isOwn: event.isOwn) {
            return Display(prefix: .none, value: .empty, sendState: event.sendState)
        }
        let value = value(for: event.content, locale: locale)
        let prefix: Prefix
        switch value {
        case .redacted, .waitingForDecryption, .invitation, .empty: prefix = .none
        default:
            if event.isOwn { prefix = .currentUser }
            else if event.roomKind == .group, let name = event.senderName, !name.isEmpty { prefix = .sender(name) }
            else { prefix = .none }
        }
        return Display(prefix: prefix, value: value, sendState: event.sendState)
    }

    private static func value(for content: Content, locale: Locale) -> Value {
        switch content {
        case let .text(body): return body.isEmpty ? .empty : .text(flattenMarkdown(body))
        case .image: return .photo
        case .video: return .video
        case .audio: return .audio
        case let .file(name): return .file(name: name?.isEmpty == true ? nil : name)
        case .sticker: return .sticker
        case .redacted: return .redacted
        case .undecryptable: return .waitingForDecryption
        case let .appNotice(lines):
            guard lines.count == 2 else { return .empty }
            // S1's exact two-line bot notice contract is Vietnamese first,
            // English second. Every non-Vietnamese app language uses the
            // English line; it must not blank Japanese or Chinese Home rows.
            let wanted = locale.language.languageCode?.identifier == "vi" ? "vi" : "en"
            let chosen = lines.first {
                String($0.localeIdentifier.split(separator: "-").first ?? "").lowercased() == wanted
            }
            return chosen.map { .appNotice($0.text) } ?? .empty
        case .none: return .empty
        }
    }

    private static let links = try! NSRegularExpression(pattern: #"!?\[([^\]]*)\]\([^)]*\)"#)

    /// A small, deliberately conservative Markdown flattening pass for roster
    /// summaries. Rich rendering remains the chat's job.
    public static func flattenMarkdown(_ source: String) -> String {
        var text = source.replacingOccurrences(of: "\n", with: " ")
        text = text.replacingOccurrences(of: "\r", with: " ")
        if text.utf8.contains(0x5B) { // "[" begins every Markdown link or image.
            let range = NSRange(text.startIndex..., in: text)
            text = links.stringByReplacingMatches(in: text, range: range, withTemplate: "$1")
        }
        text.removeAll { "*_~`#>".contains($0) }
        return text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}
