import Foundation

/// Authenticated, display-safe `io.atum.app_bot` notice parser (strict closed keys).
public struct AppBotMessage: Equatable, Hashable, Sendable {
    public enum Code: String, CaseIterable, Equatable, Hashable, Sendable {
        case needsIntake = "needs_intake"
        case unsupportedContent = "unsupported_content"
        case messageTooLong = "message_too_long"
        case cannotRead = "cannot_read"
        case unverifiedSender = "unverified_sender"
        case needsSetup = "needs_setup"
        case linkPending = "link_pending"
        case allowanceExhausted = "allowance_exhausted"
        case busy
        case rateLimited = "rate_limited"
        case appUnavailable = "app_unavailable"
        case appTimeout = "app_timeout"
        case outcomeUnknown = "outcome_unknown"
        case missedWhileOffline = "missed_while_offline"
        case sentBeforeLink = "sent_before_link"
        case andyGroupDeclined = "andy_group_declined"
        case joined
        case nowGroup = "now_group"
        case andyLeaving = "andy_leaving"
        case groupsUnavailable = "groups_unavailable"
        case directOnlyLeaving = "direct_only_leaving"
    }

    public enum Action: Equatable, Hashable, Sendable {
        case openSetup(app: String)
        case openBotDM(app: String)
        case openAppRoute(app: String, routeID: String)

        public enum Kind: String, Equatable, Hashable, Sendable {
            case openSetup = "open_setup"
            case openBotDM = "open_bot_dm"
            case openAppRoute = "open_app_route"
        }

        public var kind: Kind {
            switch self {
            case .openSetup: .openSetup
            case .openBotDM: .openBotDM
            case .openAppRoute: .openAppRoute
            }
        }

        public var app: String {
            switch self {
            case let .openSetup(app), let .openBotDM(app), let .openAppRoute(app, _): app
            }
        }
    }

    public struct Authorization: Equatable, Hashable, Sendable {
        public var expectedCatalogAppID: String
        public var expectedCatalogAppSlug: String
        public var expectedCatalogBotUserID: String
        public var itemSender: String
        public var roomIsEncrypted: Bool

        public init(expectedCatalogAppID: String, expectedCatalogAppSlug: String,
                    expectedCatalogBotUserID: String, itemSender: String, roomIsEncrypted: Bool) {
            self.expectedCatalogAppID = expectedCatalogAppID
            self.expectedCatalogAppSlug = expectedCatalogAppSlug
            self.expectedCatalogBotUserID = expectedCatalogBotUserID
            self.itemSender = itemSender
            self.roomIsEncrypted = roomIsEncrypted
        }
    }

    public var code: Code
    public var action: Action?

    public init(code: Code, action: Action?) { self.code = code; self.action = action }

    public static func parse(latestJSON: String, authorization: Authorization) -> AppBotMessage? {
        guard !authorization.expectedCatalogAppID.isEmpty, !authorization.expectedCatalogAppSlug.isEmpty,
              let content = BotWire.eventContent(latestJSON: latestJSON,
                                                 expectedSender: authorization.expectedCatalogBotUserID,
                                                 itemSender: authorization.itemSender,
                                                 roomIsEncrypted: authorization.roomIsEncrypted),
              case let .object(metadata)? = content["io.atum.app_bot"],
              BotWire.hasKeys(metadata, required: ["action", "app_id", "code", "kind", "turn_id", "v"]),
              metadata["v"]?.integer == 1,
              metadata["app_id"]?.string == authorization.expectedCatalogAppID,
              metadata["kind"]?.string == "notice",
              metadata["turn_id"]?.isNull == true,
              let code = metadata["code"]?.string.flatMap(Code.init(rawValue:)),
              let parsedAction = parseAction(metadata["action"], expectedSlug: authorization.expectedCatalogAppSlug) else {
            return nil
        }
        return AppBotMessage(code: code, action: parsedAction)
    }

    /// Returns `nil` when invalid, `.some(nil)` when JSON `null`, or `.some(action)`.
    private static func parseAction(_ value: JSONValue?, expectedSlug: String) -> Action?? {
        guard let value else { return nil }
        if value.isNull { return .some(nil) }
        guard case let .object(action) = value,
              let kind = action["kind"]?.string,
              action["app"]?.string == expectedSlug else { return nil }
        switch kind {
        case "open_setup" where BotWire.hasKeys(action, required: ["app", "kind"]):
            return .some(.openSetup(app: expectedSlug))
        case "open_bot_dm" where BotWire.hasKeys(action, required: ["app", "kind"]):
            return .some(.openBotDM(app: expectedSlug))
        case "open_app_route" where BotWire.hasKeys(action, required: ["app", "kind", "route_id"]):
            guard let routeID = action["route_id"]?.string, BotAPIRichMessage.isRouteID(routeID) else { return nil }
            return .some(.openAppRoute(app: expectedSlug, routeID: routeID))
        default:
            return nil
        }
    }
}

/// Authenticated `io.atum.bot_api/1` projection with optional v1.2 `rich` block.
public struct BotAPIMessage: Equatable, Hashable, Sendable {
    public struct URLButton: Equatable, Hashable, Sendable {
        public var label: String
        public var url: URL
        public init(label: String, url: URL) { self.label = label; self.url = url }
    }

    public struct Photo: Equatable, Hashable, Sendable {
        public var fileReference: String
        public var width: Int
        public var height: Int
        public var mimeType: String
        public var caption: String?
        public init(fileReference: String, width: Int, height: Int, mimeType: String, caption: String?) {
            self.fileReference = fileReference; self.width = width; self.height = height
            self.mimeType = mimeType; self.caption = caption
        }
    }

    public struct Authorization: Equatable, Hashable, Sendable {
        public var expectedCatalogBotUserID: String
        public var itemSender: String
        public var roomIsEncrypted: Bool
        public init(expectedCatalogBotUserID: String, itemSender: String, roomIsEncrypted: Bool) {
            self.expectedCatalogBotUserID = expectedCatalogBotUserID
            self.itemSender = itemSender; self.roomIsEncrypted = roomIsEncrypted
        }
    }

    public var botID: String
    public var publicMessageID: Int
    public var keyboard: [[URLButton]]?
    public var photo: Photo?
    public var fallbackText: String?
    public var formattedBody: String?
    public var rich: BotAPIRichMessage?

    public init(botID: String, publicMessageID: Int, keyboard: [[URLButton]]? = nil, photo: Photo? = nil,
                fallbackText: String? = nil, formattedBody: String? = nil, rich: BotAPIRichMessage? = nil) {
        self.botID = botID; self.publicMessageID = publicMessageID; self.keyboard = keyboard
        self.photo = photo; self.fallbackText = fallbackText
        self.formattedBody = formattedBody; self.rich = rich
    }

    public var displayHTML: String? {
        guard let rich else { return formattedBody }
        if case let .html(html) = rich.text { return html }
        return nil
    }

    public static let supportedRichFeatures: Set<String> = ["html_full"]

    public static func parse(latestJSON: String, authorization: Authorization) -> BotAPIMessage? {
        guard let content = BotWire.eventContent(latestJSON: latestJSON,
                                                 expectedSender: authorization.expectedCatalogBotUserID,
                                                 itemSender: authorization.itemSender,
                                                 roomIsEncrypted: authorization.roomIsEncrypted),
              case let .object(metadata)? = content["io.atum.bot_api"],
              BotWire.onlyKeys(metadata, ["version", "bot_id", "public_message_id", "keyboard", "photo", "fallback_text"]),
              metadata["version"]?.string == "io.atum.bot_api/1",
              let botID = metadata["bot_id"]?.string, BotWire.isAnyUUID(botID),
              let publicMessageID = metadata["public_message_id"]?.integer, publicMessageID > 0 else { return nil }

        let parsedPhoto: Photo?
        if let value = metadata["photo"] {
            guard case let .object(object) = value,
                  BotWire.onlyKeys(object, ["file_ref", "width", "height", "mime_type", "caption"]),
                  let fileReference = object["file_ref"]?.string,
                  fileReference.range(of: "^mref_[A-Za-z0-9_-]{16,192}$", options: .regularExpression) != nil,
                  let width = object["width"]?.integer, (1...65_535).contains(width),
                  let height = object["height"]?.integer, (1...65_535).contains(height),
                  let mimeType = object["mime_type"]?.string,
                  ["image/jpeg", "image/png", "image/webp"].contains(mimeType) else { return nil }
            let caption = object["caption"]?.string
            guard object["caption"] == nil || caption.map({ $0.utf16.count <= 1_024 }) == true else { return nil }
            parsedPhoto = Photo(fileReference: fileReference, width: width, height: height, mimeType: mimeType, caption: caption)
        } else {
            parsedPhoto = nil
        }

        let fallbackText = metadata["fallback_text"]?.string
        guard metadata["fallback_text"] == nil || fallbackText.map({ (1...4_096).contains($0.utf16.count) }) == true else { return nil }

        let formattedBody: String?
        if content["format"]?.string == "org.matrix.custom.html" {
            guard let value = content["formatted_body"]?.string, (1...16_384).contains(value.utf16.count) else { return nil }
            formattedBody = value
        } else {
            formattedBody = nil
        }

        let rich = BotAPIRichMessage.parse(content: content, botID: botID, publicMessageID: publicMessageID,
                                           supportedFeatures: supportedRichFeatures)
        return BotAPIMessage(botID: botID.lowercased(), publicMessageID: publicMessageID,
                             keyboard: parseKeyboard(metadata["keyboard"]), photo: parsedPhoto,
                             fallbackText: fallbackText, formattedBody: formattedBody, rich: rich)
    }

    private static func parseKeyboard(_ value: JSONValue?) -> [[URLButton]]? {
        guard case let .array(rows)? = value, (1...8).contains(rows.count) else { return nil }
        var keyboard = [[URLButton]]()
        for rowValue in rows {
            guard case let .array(values) = rowValue, (1...4).contains(values.count) else { return nil }
            var row = [URLButton]()
            for item in values {
                guard case let .object(button) = item,
                      BotWire.onlyKeys(button, ["label", "kind", "url"]),
                      let label = button["label"]?.string, (1...64).contains(label.utf16.count),
                      button["kind"]?.string == "url",
                      let text = button["url"]?.string, let url = URL(string: text),
                      url.scheme?.lowercased() == "https", url.host != nil,
                      url.user == nil, url.password == nil else { return nil }
                row.append(URLButton(label: label, url: url))
            }
            keyboard.append(row)
        }
        return keyboard
    }
}

/// Shared Matrix bot event envelope decoder & field validators for `AtumExtensionCore`.
enum BotWire {
    static func eventContent(latestJSON: String, expectedSender: String, itemSender: String,
                             roomIsEncrypted: Bool) -> [String: JSONValue]? {
        guard !roomIsEncrypted, !expectedSender.isEmpty, itemSender == expectedSender,
              let envelope = try? JSONDecoder().decode(JSONValue.self, from: Data(latestJSON.utf8)),
              case let .object(event) = envelope,
              event["sender"]?.string == expectedSender,
              case let .object(originalContent)? = event["content"] else { return nil }
        if case let .object(relation)? = originalContent["m.relates_to"],
           relation["rel_type"]?.string == "m.replace" {
            guard case let .object(edited)? = originalContent["m.new_content"] else { return nil }
            return edited
        }
        return originalContent
    }

    static func hasKeys(_ object: [String: JSONValue], required: Set<String>, optional: Set<String> = []) -> Bool {
        let keys = Set(object.keys)
        return required.isSubset(of: keys) && keys.isSubset(of: required.union(optional))
    }

    static func onlyKeys(_ object: [String: JSONValue], _ allowed: Set<String>) -> Bool {
        Set(object.keys).isSubset(of: allowed)
    }

    static func isAnyUUID(_ value: String) -> Bool {
        value.range(of: "^[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$", options: .regularExpression) != nil
    }
}

enum JSONValue: Decodable, Equatable {
    case object([String: JSONValue])
    case array([JSONValue])
    case string(String)
    case integer(Int)
    case number(Double)
    case bool(Bool)
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Int.self) { self = .integer(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([String: JSONValue].self) { self = .object(value) }
        else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
        else { throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value") }
    }

    var string: String? { if case let .string(v) = self { return v }; return nil }
    var integer: Int? { if case let .integer(v) = self { return v }; return nil }
    var isNull: Bool { if case .null = self { return true }; return false }
}
