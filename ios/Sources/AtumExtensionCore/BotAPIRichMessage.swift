import Foundation

/// Display-safe `io.atum.bot_api.rich/1` block (Bot API 1.2, reader rules R1–R7).
public struct BotAPIRichMessage: Equatable, Hashable, Sendable {
    public static let matrixKey = "io.atum.bot_api.rich"
    public static let version = "io.atum.bot_api.rich/1"
    public static let maxCards = 6
    public static let maxCardFields = 6
    public static let maxCardButtons = 3
    public static let maxKeyboardRows = 8
    public static let maxKeyboardColumns = 4
    public static let maxRequires = 8
    public static let maxTextHTMLUTF16 = 16_384
    public static let startParamFragmentKey = "atum_start_param"
    static let maxSafeInteger = 9_007_199_254_740_991

    public enum Text: Equatable, Hashable, Sendable { case html(String), plain(String) }
    public enum Layout: String, Equatable, Hashable, Sendable { case stack, carousel }
    public enum Notify: String, Equatable, Hashable, Sendable { case `default`, silent }
    public enum BadgeTone: String, Equatable, Hashable, Sendable, CaseIterable { case neutral, positive, warning, critical }
    public enum LinkPreview: Equatable, Hashable, Sendable { case off, url(URL) }

    public struct Badge: Equatable, Hashable, Sendable {
        public var text: String
        public var tone: BadgeTone
        public init(text: String, tone: BadgeTone) { self.text = text; self.tone = tone }
    }

    public struct Field: Equatable, Hashable, Sendable {
        public var label: String
        public var value: String
        public init(label: String, value: String) { self.label = label; self.value = value }
    }

    public struct RouteTarget: Equatable, Hashable, Sendable {
        public var routeID: String
        public var startParam: String?
        public var fallbackURL: URL
        public init(routeID: String, startParam: String?, fallbackURL: URL) {
            self.routeID = routeID; self.startParam = startParam; self.fallbackURL = fallbackURL
        }
    }

    public enum Button: Equatable, Hashable, Sendable {
        case url(label: String, url: URL)
        case route(label: String, target: RouteTarget)
        case reply(label: String, text: String)

        public var label: String {
            switch self {
            case let .url(label, _), let .route(label, _), let .reply(label, _): label
            }
        }
    }

    public enum Action: Equatable, Hashable, Sendable {
        case url(URL)
        case route(RouteTarget)
    }

    public struct Card: Equatable, Hashable, Sendable {
        public var id: String?
        public var eyebrow: String?
        public var title: String
        public var subtitle: String?
        public var fields: [Field]
        public var badge: Badge?
        public var footer: String?
        public var action: Action?
        public var buttons: [Button]

        public init(id: String? = nil, eyebrow: String? = nil, title: String, subtitle: String? = nil,
                    fields: [Field] = [], badge: Badge? = nil, footer: String? = nil,
                    action: Action? = nil, buttons: [Button] = []) {
            self.id = id; self.eyebrow = eyebrow; self.title = title; self.subtitle = subtitle
            self.fields = fields; self.badge = badge; self.footer = footer
            self.action = action; self.buttons = buttons
        }
    }

    public var text: Text
    public var cards: [Card]
    public var layout: Layout?
    public var keyboard: [[Button]]
    public var notify: Notify
    public var pushPreview: String?
    public var linkPreview: LinkPreview

    public init(text: Text, cards: [Card] = [], layout: Layout? = nil, keyboard: [[Button]] = [],
                notify: Notify = .default, pushPreview: String? = nil, linkPreview: LinkPreview = .off) {
        self.text = text; self.cards = cards; self.layout = layout; self.keyboard = keyboard
        self.notify = notify; self.pushPreview = pushPreview; self.linkPreview = linkPreview
    }

    // MARK: Reader (R1–R7)

    public static func parse(eventContentJSON: Data, botID: String, publicMessageID: Int,
                             supportedFeatures: Set<String> = []) -> BotAPIRichMessage? {
        guard case let .object(content)? = try? JSONDecoder().decode(JSONValue.self, from: eventContentJSON) else {
            return nil
        }
        return parse(content: content, botID: botID, publicMessageID: publicMessageID,
                     supportedFeatures: supportedFeatures)
    }

    static func parse(content: [String: JSONValue], botID: String, publicMessageID: Int,
                      supportedFeatures: Set<String> = []) -> BotAPIRichMessage? {
        guard case let .object(raw)? = content[matrixKey],
              let body = content["body"]?.string, !body.isEmpty,
              isUUID(botID), (1...maxSafeInteger).contains(publicMessageID),
              raw["version"]?.string == version,
              let richBotID = raw["bot_id"]?.string, richBotID.lowercased() == botID.lowercased(),
              raw["public_message_id"]?.integer == publicMessageID else { return nil }

        if let requires = raw["requires"] {
            guard case let .array(values) = requires, values.count <= maxRequires else { return nil }
            let names = values.compactMap(\.string)
            guard names.count == values.count, names.allSatisfy(isFeatureName),
                  names.allSatisfy(supportedFeatures.contains) else { return nil }
        }

        var text = Text.plain(body)
        if let value = raw["text_html"] {
            guard let html = value.string, (1...maxTextHTMLUTF16).contains(html.utf16.count) else { return nil }
            text = .html(html)
        }
        guard let notify = optionalDefault(raw["notify"], default: Notify.default, { $0.string.flatMap(Notify.init(rawValue:)) }),
              let pushPreview = optionalValue(raw["push_preview"], { singleLine($0, max: 160) }),
              let linkPreview = optionalDefault(raw["link_preview"], default: LinkPreview.off, parseLinkPreview) else {
            return nil
        }

        var keyboard = [[Button]]()
        if let value = raw["keyboard"], let degraded = degradeKeyboard(value) {
            guard let parsed = parseKeyboard(degraded) else { return nil }
            keyboard = parsed
        }
        var cards = [Card]()
        var declaredLayout: JSONValue?
        if let value = raw["cards"] {
            if let degraded = degradeCards(value) {
                guard let parsed = parseCards(degraded) else { return nil }
                cards = parsed
                declaredLayout = raw["layout"]
            }
        } else {
            declaredLayout = raw["layout"]
        }
        var layout: Layout?
        if let declaredLayout {
            guard let parsed = declaredLayout.string.flatMap(Layout.init(rawValue:)), !cards.isEmpty else { return nil }
            layout = parsed
        }
        if !cards.isEmpty, layout == nil { layout = cards.count > 1 ? .carousel : .stack }

        return BotAPIRichMessage(text: text, cards: cards, layout: layout, keyboard: keyboard,
                                 notify: notify, pushPreview: pushPreview, linkPreview: linkPreview)
    }

    // MARK: R5 degradation

    private static let knownButtonKinds: Set<String> = ["url", "route", "reply"]
    private static let knownActionKinds: Set<String> = ["url", "route"]
    private enum Degraded { case keep(JSONValue), drop }

    private static func degradeButton(_ raw: JSONValue) -> Degraded {
        guard case let .object(object) = raw, let kind = object["kind"]?.string,
              !knownButtonKinds.contains(kind), isKindToken(kind) else { return .keep(raw) }
        guard let label = object["label"].flatMap({ singleLine($0, max: 64) }),
              let url = object["url"]?.string.flatMap(buttonURLString) else { return .drop }
        return .keep(.object(["kind": .string("url"), "label": .string(label), "url": .string(url)]))
    }

    private static func degradeAction(_ raw: JSONValue) -> Degraded {
        guard case let .object(object) = raw, let kind = object["kind"]?.string,
              !knownActionKinds.contains(kind), isKindToken(kind) else { return .keep(raw) }
        guard let url = object["url"]?.string.flatMap(buttonURLString) else { return .drop }
        return .keep(.object(["kind": .string("url"), "url": .string(url)]))
    }

    private static func degradeKeyboard(_ raw: JSONValue) -> JSONValue? {
        guard case let .array(rows) = raw, !rows.isEmpty else { return raw }
        var kept = [JSONValue]()
        for rowValue in rows {
            guard case let .array(buttons) = rowValue, !buttons.isEmpty else { return raw }
            let row = buttons.compactMap { if case let .keep(v) = degradeButton($0) { return v }; return nil }
            if !row.isEmpty { kept.append(.array(row)) }
        }
        return kept.isEmpty ? nil : .array(kept)
    }

    private static func degradeCards(_ raw: JSONValue) -> JSONValue? {
        guard case let .array(cards) = raw, !cards.isEmpty else { return raw }
        var kept = [JSONValue]()
        for cardValue in cards {
            guard case var .object(card) = cardValue else { return raw }
            if let kind = card["kind"]?.string, kind != "card", isKindToken(kind) { continue }
            if let action = card["action"] {
                if case let .keep(value) = degradeAction(action) { card["action"] = value } else { card["action"] = nil }
            }
            if let buttonsValue = card["buttons"] {
                guard case let .array(buttons) = buttonsValue, !buttons.isEmpty else { return raw }
                let degraded = buttons.compactMap { if case let .keep(v) = degradeButton($0) { return v }; return nil }
                card["buttons"] = degraded.isEmpty ? nil : .array(degraded)
            }
            kept.append(.object(card))
        }
        return kept.isEmpty ? nil : .array(kept)
    }

    // MARK: R6 strict shapes

    private static func parseKeyboard(_ value: JSONValue) -> [[Button]]? {
        guard case let .array(rows) = value, (1...maxKeyboardRows).contains(rows.count) else { return nil }
        return allOrNil(rows) { rowValue in
            guard case let .array(values) = rowValue, (1...maxKeyboardColumns).contains(values.count) else { return nil }
            return allOrNil(values, parseButton)
        }
    }

    private static func parseButton(_ value: JSONValue) -> Button? {
        guard case let .object(object) = value, let kind = object["kind"]?.string else { return nil }
        switch kind {
        case "url":
            guard BotWire.hasKeys(object, required: ["kind", "label", "url"]),
                  let label = object["label"]?.string, (1...64).contains(label.utf16.count),
                  let url = object["url"].flatMap(buttonURL) else { return nil }
            return .url(label: label, url: url)
        case "route":
            guard BotWire.hasKeys(object, required: ["kind", "label", "route_id", "url"], optional: ["start_param"]),
                  let label = object["label"].flatMap({ singleLine($0, max: 64) }),
                  let target = parseRouteTarget(object) else { return nil }
            return .route(label: label, target: target)
        case "reply":
            guard BotWire.hasKeys(object, required: ["kind", "label", "text"]),
                  let label = object["label"].flatMap({ singleLine($0, max: 64) }),
                  let text = object["text"].flatMap({ singleLine($0, max: 256) }) else { return nil }
            return .reply(label: label, text: text)
        default:
            return nil
        }
    }

    private static func parseRouteTarget(_ object: [String: JSONValue]) -> RouteTarget? {
        guard let routeID = object["route_id"]?.string, isRouteID(routeID),
              let url = object["url"].flatMap(buttonURL),
              let startParam = optionalValue(object["start_param"], { $0.string.flatMap { isStartParam($0) ? $0 : nil } }) else {
            return nil
        }
        return RouteTarget(routeID: routeID, startParam: startParam, fallbackURL: url)
    }

    private static func parseAction(_ value: JSONValue) -> Action? {
        guard case let .object(object) = value, let kind = object["kind"]?.string else { return nil }
        switch kind {
        case "url" where BotWire.hasKeys(object, required: ["kind", "url"]):
            return object["url"].flatMap(buttonURL).map(Action.url)
        case "route" where BotWire.hasKeys(object, required: ["kind", "route_id", "url"], optional: ["start_param"]):
            return parseRouteTarget(object).map(Action.route)
        default:
            return nil
        }
    }

    private static func parseCards(_ value: JSONValue) -> [Card]? {
        guard case let .array(values) = value, (1...maxCards).contains(values.count) else { return nil }
        return allOrNil(values, parseCard)
    }

    private static func parseCard(_ value: JSONValue) -> Card? {
        guard case let .object(object) = value,
              BotWire.hasKeys(object, required: ["kind", "title"],
                              optional: ["id", "eyebrow", "subtitle", "fields", "badge", "footer", "action", "buttons"]),
              object["kind"]?.string == "card",
              let title = object["title"].flatMap({ singleLine($0, max: 120) }),
              let id = optionalValue(object["id"], { $0.string.flatMap { isStartParam($0) ? $0 : nil } }),
              let eyebrow = optionalValue(object["eyebrow"], { singleLine($0, max: 40) }),
              let subtitle = optionalValue(object["subtitle"], { singleLine($0, max: 240) }),
              let footer = optionalValue(object["footer"], { singleLine($0, max: 120) }),
              let fields = optionalDefault(object["fields"], default: [Field](), parseFields),
              let badge = optionalValue(object["badge"], parseBadge),
              let action = optionalValue(object["action"], parseAction),
              let buttons = optionalDefault(object["buttons"], default: [Button](), parseCardButtons) else { return nil }
        return Card(id: id, eyebrow: eyebrow, title: title, subtitle: subtitle, fields: fields,
                    badge: badge, footer: footer, action: action, buttons: buttons)
    }

    private static func parseFields(_ value: JSONValue) -> [Field]? {
        guard case let .array(entries) = value, (1...maxCardFields).contains(entries.count) else { return nil }
        return allOrNil(entries) { entry in
            guard case let .object(field) = entry, BotWire.hasKeys(field, required: ["label", "value"]),
                  let label = field["label"].flatMap({ singleLine($0, max: 40) }),
                  let text = field["value"].flatMap({ singleLine($0, max: 120) }) else { return nil }
            return Field(label: label, value: text)
        }
    }

    private static func parseBadge(_ value: JSONValue) -> Badge? {
        guard case let .object(badge) = value, BotWire.hasKeys(badge, required: ["text", "tone"]),
              let text = badge["text"].flatMap({ singleLine($0, max: 24) }),
              let tone = badge["tone"]?.string.flatMap(BadgeTone.init(rawValue:)) else { return nil }
        return Badge(text: text, tone: tone)
    }

    private static func parseCardButtons(_ value: JSONValue) -> [Button]? {
        guard case let .array(entries) = value, (1...maxCardButtons).contains(entries.count) else { return nil }
        return allOrNil(entries, parseButton)
    }

    private static func parseLinkPreview(_ value: JSONValue) -> LinkPreview? {
        guard case let .object(object) = value, let mode = object["mode"]?.string else { return nil }
        switch mode {
        case "off" where BotWire.hasKeys(object, required: ["mode"]): return .off
        case "url" where BotWire.hasKeys(object, required: ["mode", "url"]):
            return object["url"].flatMap(buttonURL).map(LinkPreview.url)
        default: return nil
        }
    }

    // MARK: Primitive checks

    /// Absent key returns `fallback`; present key must parse or fails (`nil`).
    private static func optionalDefault<T>(_ raw: JSONValue?, default fallback: T, _ parse: (JSONValue) -> T?) -> T? {
        guard let raw else { return fallback }
        return parse(raw)
    }

    /// Absent key returns `.some(nil)`; present key must parse into `.some(value)` or fails (`nil`).
    private static func optionalValue<T>(_ raw: JSONValue?, _ parse: (JSONValue) -> T?) -> T?? {
        guard let raw else { return .some(nil) }
        guard let parsed = parse(raw) else { return nil }
        return .some(parsed)
    }

    private static func allOrNil<A, B>(_ values: [A], _ transform: (A) -> B?) -> [B]? {
        let out = values.compactMap(transform)
        return out.count == values.count ? out : nil
    }

    private static func singleLine(_ value: JSONValue, max: Int) -> String? {
        guard let text = value.string, (1...max).contains(text.utf16.count),
              !text.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { return nil }
        return text
    }

    private static func buttonURLString(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.unicodeScalars.contains(where: { $0 == "\t" || $0 == "\n" || $0 == "\r" }),
              let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              URL(string: trimmed) != nil else { return nil }
        return trimmed
    }

    private static func buttonURL(_ value: JSONValue) -> URL? {
        value.string.flatMap(buttonURLString).flatMap { URL(string: $0) }
    }

    private static func isUUID(_ value: String) -> Bool {
        guard value.utf8.count == 36 else { return false }
        let lower = value.lowercased()
        if lower == "00000000-0000-0000-0000-000000000000" || lower == "ffffffff-ffff-ffff-ffff-ffffffffffff" { return true }
        for (index, scalar) in lower.unicodeScalars.enumerated() {
            switch index {
            case 8, 13, 18, 23: guard scalar == "-" else { return false }
            case 14: guard ("1"..."8").contains(scalar) else { return false }
            case 19: guard ["8", "9", "a", "b"].contains(scalar) else { return false }
            default: guard ("0"..."9").contains(scalar) || ("a"..."f").contains(scalar) else { return false }
            }
        }
        return true
    }

    private static func isLowerAlpha(_ s: Unicode.Scalar) -> Bool { ("a"..."z").contains(s) }
    private static func isDigit(_ s: Unicode.Scalar) -> Bool { ("0"..."9").contains(s) }

    static func isRouteID(_ value: String) -> Bool { token(value, maxLength: 64, extra: ["_", "-"]) }

    package static func isStartParam(_ value: String) -> Bool {
        let scalars = value.unicodeScalars
        return (1...64).contains(scalars.count) && scalars.allSatisfy {
            isLowerAlpha($0) || ("A"..."Z").contains($0) || isDigit($0) || $0 == "_" || $0 == "-"
        }
    }

    private static func isFeatureName(_ value: String) -> Bool { token(value, maxLength: 32, extra: ["_", ".", "-"]) }
    private static func isKindToken(_ value: String) -> Bool { token(value, maxLength: 32, extra: ["_", "-"]) }

    private static func token(_ value: String, maxLength: Int, extra: Set<Unicode.Scalar>) -> Bool {
        let scalars = value.unicodeScalars
        guard let first = scalars.first, isLowerAlpha(first), scalars.count <= maxLength else { return false }
        return scalars.allSatisfy { isLowerAlpha($0) || isDigit($0) || extra.contains($0) }
    }
}
