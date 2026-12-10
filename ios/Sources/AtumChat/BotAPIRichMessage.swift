import Foundation

/// The display-safe `io.atum.bot_api.rich/1` block of one Bot API message
/// (`atum.bot-api/1.2`, `@atum/protocol/bot-api` `parseBotApiRichRenderModel`).
///
/// The block is a sibling of the frozen `io.atum.bot_api` key and only ever
/// read through `BotAPIMessage.parse`, so it inherits that parser's
/// authority checks: a plain room, the exact catalog bot as both the item's
/// and the raw event's sender, and `m.new_content` alone for an edit. On top
/// of those it follows the reader rules:
/// - R1/R2: the block binds to the v1 block's `bot_id` and
///   `public_message_id`, or it is discarded;
/// - R3: a `requires` feature this client lacks discards the block;
/// - R4: unknown top-level keys are ignored;
/// - R5: an unknown lowercase element `kind` degrades alone (a `url` button
///   or action when it carries a valid label and URL, else it is dropped);
/// - R6: a malformed known shape discards the block, never the message;
/// - R7: clean `text_html` when present, else the plain `body`.
///
/// Nothing here names an app: every catalog bot's block reads the same way.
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
    /// The client-side fragment that carries a route's `start_param` into
    /// the app's signed launch page (`#atum_start_param=…`).
    public static let startParamFragmentKey = "atum_start_param"

    public enum Text: Equatable, Hashable, Sendable {
        case html(String)
        case plain(String)
    }

    public enum Layout: String, Equatable, Hashable, Sendable {
        case stack
        case carousel
    }

    public enum Notify: String, Equatable, Hashable, Sendable {
        case `default`
        case silent
    }

    public enum BadgeTone: String, Equatable, Hashable, Sendable, CaseIterable {
        case neutral
        case positive
        case warning
        case critical
    }

    public struct Badge: Equatable, Hashable, Sendable {
        public var text: String
        public var tone: BadgeTone

        public init(text: String, tone: BadgeTone) {
            self.text = text
            self.tone = tone
        }
    }

    public struct Field: Equatable, Hashable, Sendable {
        public var label: String
        public var value: String

        public init(label: String, value: String) {
            self.label = label
            self.value = value
        }
    }

    /// A declared app route, with the web page it falls back to.
    public struct RouteTarget: Equatable, Hashable, Sendable {
        public var routeID: String
        public var startParam: String?
        public var fallbackURL: URL

        public init(routeID: String, startParam: String?, fallbackURL: URL) {
            self.routeID = routeID
            self.startParam = startParam
            self.fallbackURL = fallbackURL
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
            self.id = id
            self.eyebrow = eyebrow
            self.title = title
            self.subtitle = subtitle
            self.fields = fields
            self.badge = badge
            self.footer = footer
            self.action = action
            self.buttons = buttons
        }
    }

    public enum LinkPreview: Equatable, Hashable, Sendable {
        case off
        case url(URL)
    }

    public var text: Text
    public var cards: [Card]
    /// Nil when there are no cards; otherwise the declared layout, or a
    /// carousel for several cards and a stack for one.
    public var layout: Layout?
    public var keyboard: [[Button]]
    public var notify: Notify
    public var pushPreview: String?
    public var linkPreview: LinkPreview

    public init(text: Text, cards: [Card] = [], layout: Layout? = nil, keyboard: [[Button]] = [],
                notify: Notify = .default, pushPreview: String? = nil, linkPreview: LinkPreview = .off) {
        self.text = text
        self.cards = cards
        self.layout = layout
        self.keyboard = keyboard
        self.notify = notify
        self.pushPreview = pushPreview
        self.linkPreview = linkPreview
    }

    // MARK: Reader (R1–R7)

    /// The reference reader over raw event content (the Matrix event's
    /// `content`, or an edit's `m.new_content`) and the already-authenticated
    /// v1 binding. Shared conformance vectors drive it directly; the app
    /// reaches it only through `BotAPIMessage.parse`.
    public static func parse(eventContentJSON: Data, botID: String, publicMessageID: Int,
                             supportedFeatures: Set<String> = []) -> BotAPIRichMessage? {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: eventContentJSON),
              case let .object(content) = value else { return nil }
        return parse(content: content, botID: botID, publicMessageID: publicMessageID,
                     supportedFeatures: supportedFeatures)
    }

    static func parse(content: [String: JSONValue], botID: String, publicMessageID: Int,
                      supportedFeatures: Set<String> = []) -> BotAPIRichMessage? {
        guard case let .object(raw)? = content[matrixKey] else { return nil }

        // R1/R2: a valid v1 binding that the rich block repeats exactly.
        guard let body = content["body"]?.string, !body.isEmpty,
              isUUID(botID), publicMessageID > 0, publicMessageID <= maxSafeInteger,
              raw["version"]?.string == version,
              let richBotID = raw["bot_id"]?.string, richBotID.lowercased() == botID.lowercased(),
              raw["public_message_id"]?.integer == publicMessageID else { return nil }

        // R3: every required feature must be one this reader supports.
        if let requires = raw["requires"] {
            guard case let .array(values) = requires, values.count <= maxRequires else { return nil }
            let names = values.compactMap(\.string)
            guard names.count == values.count, names.allSatisfy(isFeatureName),
                  names.allSatisfy(supportedFeatures.contains) else { return nil }
        }

        // R4: only the known top-level keys are read. R6: each is strict.
        var text = Text.plain(body)
        if let value = raw["text_html"] {
            guard let html = value.string, (1...maxTextHTMLUTF16).contains(html.utf16.count) else { return nil }
            text = .html(html)
        }
        var notify = Notify.default
        if let value = raw["notify"] {
            guard let parsed = value.string.flatMap(Notify.init(rawValue:)) else { return nil }
            notify = parsed
        }
        var pushPreview: String?
        if let value = raw["push_preview"] {
            guard let preview = singleLine(value, max: 160) else { return nil }
            pushPreview = preview
        }
        var linkPreview = LinkPreview.off
        if let value = raw["link_preview"] {
            guard let parsed = parseLinkPreview(value) else { return nil }
            linkPreview = parsed
        }

        // R5 then R6: degrade unknown element kinds, then validate strictly.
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
            guard let parsed = declaredLayout.string.flatMap(Layout.init(rawValue:)), !cards.isEmpty else {
                return nil
            }
            layout = parsed
        }
        if !cards.isEmpty, layout == nil { layout = cards.count > 1 ? .carousel : .stack }

        return BotAPIRichMessage(text: text, cards: cards, layout: layout, keyboard: keyboard,
                                 notify: notify, pushPreview: pushPreview, linkPreview: linkPreview)
    }

    // MARK: R5 degradation

    private static let knownButtonKinds: Set<String> = ["url", "route", "reply"]
    private static let knownActionKinds: Set<String> = ["url", "route"]

    private enum Degraded {
        case keep(JSONValue)
        case drop
    }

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

    /// Nil: every row degraded away, so the keyboard is absent. A shape the
    /// degradation cannot read is returned as-is for strict validation to
    /// reject.
    private static func degradeKeyboard(_ raw: JSONValue) -> JSONValue? {
        guard case let .array(rows) = raw, !rows.isEmpty else { return raw }
        var kept = [JSONValue]()
        for rowValue in rows {
            guard case let .array(buttons) = rowValue, !buttons.isEmpty else { return raw }
            let row = degradeButtons(buttons)
            if !row.isEmpty { kept.append(.array(row)) }
        }
        return kept.isEmpty ? nil : .array(kept)
    }

    private static func degradeButtons(_ buttons: [JSONValue]) -> [JSONValue] {
        buttons.compactMap {
            if case let .keep(value) = degradeButton($0) { return value }
            return nil
        }
    }

    private static func degradeCards(_ raw: JSONValue) -> JSONValue? {
        guard case let .array(cards) = raw, !cards.isEmpty else { return raw }
        var kept = [JSONValue]()
        for cardValue in cards {
            guard case var .object(card) = cardValue else { return raw }
            if let kind = card["kind"]?.string, kind != "card", isKindToken(kind) { continue }
            if let action = card["action"] {
                switch degradeAction(action) {
                case let .keep(value): card["action"] = value
                case .drop: card["action"] = nil
                }
            }
            if let buttonsValue = card["buttons"] {
                guard case let .array(buttons) = buttonsValue, !buttons.isEmpty else { return raw }
                let degraded = degradeButtons(buttons)
                card["buttons"] = degraded.isEmpty ? nil : .array(degraded)
            }
            kept.append(.object(card))
        }
        return kept.isEmpty ? nil : .array(kept)
    }

    // MARK: R6 strict shapes

    private static func parseKeyboard(_ value: JSONValue) -> [[Button]]? {
        guard case let .array(rows) = value, (1...maxKeyboardRows).contains(rows.count) else { return nil }
        var keyboard = [[Button]]()
        for rowValue in rows {
            guard case let .array(values) = rowValue, (1...maxKeyboardColumns).contains(values.count) else {
                return nil
            }
            let row = values.compactMap(parseButton)
            guard row.count == values.count else { return nil }
            keyboard.append(row)
        }
        return keyboard
    }

    private static func parseButton(_ value: JSONValue) -> Button? {
        guard case let .object(object) = value, let kind = object["kind"]?.string else { return nil }
        switch kind {
        case "url":
            guard hasKeys(object, required: ["kind", "label", "url"]),
                  let label = object["label"]?.string, (1...64).contains(label.utf16.count),
                  let url = object["url"].flatMap(buttonURL) else { return nil }
            return .url(label: label, url: url)
        case "route":
            guard hasKeys(object, required: ["kind", "label", "route_id", "url"], optional: ["start_param"]),
                  let label = object["label"].flatMap({ singleLine($0, max: 64) }),
                  let target = parseRouteTarget(object) else { return nil }
            return .route(label: label, target: target)
        case "reply":
            guard hasKeys(object, required: ["kind", "label", "text"]),
                  let label = object["label"].flatMap({ singleLine($0, max: 64) }),
                  let text = object["text"].flatMap({ singleLine($0, max: 256) }) else { return nil }
            return .reply(label: label, text: text)
        default:
            return nil
        }
    }

    private static func parseRouteTarget(_ object: [String: JSONValue]) -> RouteTarget? {
        guard let routeID = object["route_id"]?.string, isRouteID(routeID),
              let url = object["url"].flatMap(buttonURL) else { return nil }
        var startParam: String?
        if let value = object["start_param"] {
            guard let param = value.string, isStartParam(param) else { return nil }
            startParam = param
        }
        return RouteTarget(routeID: routeID, startParam: startParam, fallbackURL: url)
    }

    private static func parseAction(_ value: JSONValue) -> Action? {
        guard case let .object(object) = value, let kind = object["kind"]?.string else { return nil }
        switch kind {
        case "url":
            guard hasKeys(object, required: ["kind", "url"]),
                  let url = object["url"].flatMap(buttonURL) else { return nil }
            return .url(url)
        case "route":
            guard hasKeys(object, required: ["kind", "route_id", "url"], optional: ["start_param"]),
                  let target = parseRouteTarget(object) else { return nil }
            return .route(target)
        default:
            return nil
        }
    }

    private static func parseCards(_ value: JSONValue) -> [Card]? {
        guard case let .array(values) = value, (1...maxCards).contains(values.count) else { return nil }
        let cards = values.compactMap(parseCard)
        return cards.count == values.count ? cards : nil
    }

    private static func parseCard(_ value: JSONValue) -> Card? {
        guard case let .object(object) = value,
              hasKeys(object, required: ["kind", "title"],
                      optional: ["id", "eyebrow", "subtitle", "fields", "badge", "footer", "action", "buttons"]),
              object["kind"]?.string == "card",
              let title = object["title"].flatMap({ singleLine($0, max: 120) }) else { return nil }
        var card = Card(title: title)
        if let value = object["id"] {
            guard let id = value.string, isStartParam(id) else { return nil }
            card.id = id
        }
        if let value = object["eyebrow"] {
            guard let eyebrow = singleLine(value, max: 40) else { return nil }
            card.eyebrow = eyebrow
        }
        if let value = object["subtitle"] {
            guard let subtitle = singleLine(value, max: 240) else { return nil }
            card.subtitle = subtitle
        }
        if let value = object["footer"] {
            guard let footer = singleLine(value, max: 120) else { return nil }
            card.footer = footer
        }
        if let value = object["fields"] {
            guard case let .array(entries) = value, (1...maxCardFields).contains(entries.count) else { return nil }
            for entry in entries {
                guard case let .object(field) = entry, hasKeys(field, required: ["label", "value"]),
                      let label = field["label"].flatMap({ singleLine($0, max: 40) }),
                      let text = field["value"].flatMap({ singleLine($0, max: 120) }) else { return nil }
                card.fields.append(Field(label: label, value: text))
            }
        }
        if let value = object["badge"] {
            guard case let .object(badge) = value, hasKeys(badge, required: ["text", "tone"]),
                  let text = badge["text"].flatMap({ singleLine($0, max: 24) }),
                  let tone = badge["tone"]?.string.flatMap(BadgeTone.init(rawValue:)) else { return nil }
            card.badge = Badge(text: text, tone: tone)
        }
        if let value = object["action"] {
            guard let action = parseAction(value) else { return nil }
            card.action = action
        }
        if let value = object["buttons"] {
            guard case let .array(entries) = value, (1...maxCardButtons).contains(entries.count) else { return nil }
            let buttons = entries.compactMap(parseButton)
            guard buttons.count == entries.count else { return nil }
            card.buttons = buttons
        }
        return card
    }

    private static func parseLinkPreview(_ value: JSONValue) -> LinkPreview? {
        guard case let .object(object) = value, let mode = object["mode"]?.string else { return nil }
        switch mode {
        case "off" where hasKeys(object, required: ["mode"]):
            return .off
        case "url" where hasKeys(object, required: ["mode", "url"]):
            return object["url"].flatMap(buttonURL).map(LinkPreview.url)
        default:
            return nil
        }
    }

    // MARK: Primitive checks

    static let maxSafeInteger = 9_007_199_254_740_991

    private static func hasKeys(_ object: [String: JSONValue], required: Set<String>,
                                optional: Set<String> = []) -> Bool {
        let keys = Set(object.keys)
        return required.isSubset(of: keys) && keys.isSubset(of: required.union(optional))
    }

    /// One non-empty line of at most `max` UTF-16 units, with no C0 control
    /// character and no DEL (protocol `singleLine`).
    private static func singleLine(_ value: JSONValue, max: Int) -> String? {
        guard let text = value.string, (1...max).contains(text.utf16.count),
              !text.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { return nil }
        return text
    }

    /// An `https` URL with a host and no credentials, as the protocol's URL
    /// check reads it (surrounding whitespace trimmed). A tab or line break
    /// inside is refused outright rather than silently stripped.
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
        if lower == "00000000-0000-0000-0000-000000000000" || lower == "ffffffff-ffff-ffff-ffff-ffffffffffff" {
            return true
        }
        let scalars = Array(lower.unicodeScalars)
        for (index, scalar) in scalars.enumerated() {
            switch index {
            case 8, 13, 18, 23:
                guard scalar == "-" else { return false }
            case 14:
                guard ("1"..."8").contains(scalar) else { return false }
            case 19:
                guard ["8", "9", "a", "b"].contains(scalar) else { return false }
            default:
                guard ("0"..."9").contains(scalar) || ("a"..."f").contains(scalar) else { return false }
            }
        }
        return true
    }

    private static func isLowerAlpha(_ scalar: Unicode.Scalar) -> Bool { ("a"..."z").contains(scalar) }
    private static func isDigit(_ scalar: Unicode.Scalar) -> Bool { ("0"..."9").contains(scalar) }

    /// `^[a-z][a-z0-9_-]{0,63}$` (protocol `AppRouteIdSchema`).
    static func isRouteID(_ value: String) -> Bool {
        token(value, maxLength: 64, extra: ["_", "-"])
    }

    /// `^[A-Za-z0-9_-]{1,64}$` (`start_param`, card `id`).
    static func isStartParam(_ value: String) -> Bool {
        let scalars = value.unicodeScalars
        guard (1...64).contains(scalars.count) else { return false }
        return scalars.allSatisfy {
            isLowerAlpha($0) || ("A"..."Z").contains($0) || isDigit($0) || $0 == "_" || $0 == "-"
        }
    }

    /// `^[a-z][a-z0-9_.-]{0,31}$` (a `requires` feature name).
    private static func isFeatureName(_ value: String) -> Bool {
        token(value, maxLength: 32, extra: ["_", ".", "-"])
    }

    /// `^[a-z][a-z0-9_-]{0,31}$` (an element `kind` that may degrade).
    private static func isKindToken(_ value: String) -> Bool {
        token(value, maxLength: 32, extra: ["_", "-"])
    }

    private static func token(_ value: String, maxLength: Int, extra: Set<Unicode.Scalar>) -> Bool {
        let scalars = value.unicodeScalars
        guard let first = scalars.first, isLowerAlpha(first), scalars.count <= maxLength else { return false }
        return scalars.allSatisfy { isLowerAlpha($0) || isDigit($0) || extra.contains($0) }
    }
}

// MARK: Display and tap policy (App Store 3.1.1 / 3.1.3(b))

extension BotAPIRichMessage {
    /// What the chat draws for one typed button.
    public enum Availability: Equatable, Hashable, Sendable {
        case enabled
        /// Drawn, but a tap does nothing (an older message's reply button).
        case disabled
        /// Never drawn: a held purchase page or route, a route the app's held
        /// manifest does not declare launchable, or a refused link.
        case hidden
    }

    public struct DisplayContext: Equatable, Sendable {
        /// The catalog app's purchase route, held on iOS with every commerce
        /// route (`LinkPolicy.holdsAppRoute`).
        public var purchaseRouteID: String?
        /// Reply buttons send only from the newest bot message in the exact
        /// one-to-one catalog-bot chat (`replyRowID`).
        public var acceptsReplies: Bool
        /// The message's sender is the chat's own catalog app, so its routes
        /// (and that app's purchase route) are known. Without it no route
        /// button or route action is drawn.
        public var knowsApp: Bool
        /// The route ids the app's currently held manifest declares
        /// launchable (`AppBotChatChipsRouteGate.launchableRouteIDs`: session
        /// routes of a manifest that supports launch). With the platform's
        /// iOS reviewed-route filter these are only reviewed routes. Empty
        /// while no manifest is held, so no route is drawn (fail closed).
        public var launchableRouteIDs: Set<String>

        public init(purchaseRouteID: String?, acceptsReplies: Bool, knowsApp: Bool = true,
                    launchableRouteIDs: Set<String> = []) {
            self.purchaseRouteID = purchaseRouteID
            self.acceptsReplies = acceptsReplies
            self.knowsApp = knowsApp
            self.launchableRouteIDs = launchableRouteIDs
        }
    }

    public struct VisibleButton: Equatable, Hashable, Sendable {
        public var button: Button
        public var isEnabled: Bool

        public init(button: Button, isEnabled: Bool) {
            self.button = button
            self.isEnabled = isEnabled
        }
    }

    /// Whether a bot-supplied web page may open: an ordinary `https` page
    /// (`LinkPolicy.decision`), and, because these messages only ever come
    /// from a catalog app's bot, no checkout, pricing or billing path either
    /// (`LinkPolicy.appContentDecision`). A held page draws no button, so no
    /// purchase destination outside Apple IAP is ever offered.
    public static func opens(_ url: URL) -> Bool {
        guard case .openInApp = LinkPolicy.decision(for: url) else { return false }
        return LinkPolicy.appContentDecision(for: url) == .allow
    }

    /// A route is drawn only for the chat's own app, when the app's held
    /// manifest declares it launchable, it is no commerce or purchase route,
    /// and its fallback page is a valid `https` page on no payment host and no
    /// commerce path or hash route (`LinkPolicy.appContentDecision`). The
    /// fallback page is never opened (a route opens only through the signed
    /// launch), so it is a visibility condition only, without the hold on
    /// links to a registered app origin: a reviewed route whose fallback sits
    /// on the app's own host is still drawn.
    public static func opens(_ target: RouteTarget, in context: DisplayContext) -> Bool {
        context.knowsApp && context.launchableRouteIDs.contains(target.routeID)
            && !LinkPolicy.holdsAppRoute(target.routeID, purchaseRouteID: context.purchaseRouteID)
            && LinkPolicy.appContentDecision(for: target.fallbackURL) == .allow
    }

    public static func availability(of button: Button, in context: DisplayContext) -> Availability {
        switch button {
        case let .url(_, url):
            opens(url) ? .enabled : .hidden
        case let .route(_, target):
            opens(target, in: context) ? .enabled : .hidden
        case .reply:
            context.acceptsReplies ? .enabled : .disabled
        }
    }

    /// The buttons to draw, in order, without the hidden ones.
    public static func visible(_ buttons: [Button], in context: DisplayContext) -> [VisibleButton] {
        buttons.compactMap { button in
            switch availability(of: button, in: context) {
            case .enabled: VisibleButton(button: button, isEnabled: true)
            case .disabled: VisibleButton(button: button, isEnabled: false)
            case .hidden: nil
            }
        }
    }

    /// The keyboard rows to draw; a row whose every button is hidden goes.
    public func visibleKeyboard(in context: DisplayContext) -> [[VisibleButton]] {
        keyboard.map { Self.visible($0, in: context) }.filter { !$0.isEmpty }
    }

    /// A card's tap target, or nil when the card is not tappable.
    public static func visibleAction(of card: Card, in context: DisplayContext) -> Action? {
        switch card.action {
        case let .url(url)?: opens(url) ? card.action : nil
        case let .route(target)?:
            opens(target, in: context) ? card.action : nil
        case nil: nil
        }
    }

    /// The signed launch page for a route button (`atum.app-launch`), with
    /// the button's `start_param` appended by the client as a fragment
    /// after the launch response was validated. A fragment never reaches a
    /// server and the signed query is untouched; the parameter is never put
    /// on the fallback page or any other origin. Nil when the launch URL is
    /// not a fragment-free `https` URL or the parameter is malformed.
    public static func launchURL(_ signedLaunchURL: URL, startParam: String?) -> URL? {
        guard let startParam else { return signedLaunchURL }
        let absolute = signedLaunchURL.absoluteString
        guard isStartParam(startParam), signedLaunchURL.scheme?.lowercased() == "https",
              signedLaunchURL.fragment == nil, !absolute.contains("#") else { return nil }
        return URL(string: absolute + "#" + startParamFragmentKey + "=" + startParam)
    }

    /// Confirmed one-to-one membership with the exact catalog bot. Fails closed
    /// while membership is unknown (`confirmedMemberUserIDs == nil`), in a
    /// thread, or whenever any third member is present so reply buttons can
    /// never post into a group room.
    public static func isConfirmedOneToOneBotRoom(kind: RoomKind,
                                                  ownUserID: String,
                                                  expectedBotUserID: String?,
                                                  confirmedMemberUserIDs: Set<String>?,
                                                  isThread: Bool = false) -> Bool {
        guard kind == .appBot, !isThread,
              !ownUserID.isEmpty,
              let expectedBotUserID, !expectedBotUserID.isEmpty,
              expectedBotUserID != ownUserID,
              let members = confirmedMemberUserIDs else { return false }
        let others = members.subtracting([ownUserID])
        return others == [expectedBotUserID]
    }

    /// The row whose reply buttons send: the newest incoming event in a
    /// confirmed one-to-one catalog-bot chat, when it is a rich Bot API message
    /// from that exact bot. Any later bot message (rich or not) retires the
    /// earlier replies.
    public static func replyRowID(in rows: [ChatRow],
                                  kind: RoomKind,
                                  ownUserID: String,
                                  expectedBotUserID: String?,
                                  confirmedMemberUserIDs: Set<String>?,
                                  isThread: Bool = false) -> String? {
        guard isConfirmedOneToOneBotRoom(kind: kind,
                                         ownUserID: ownUserID,
                                         expectedBotUserID: expectedBotUserID,
                                         confirmedMemberUserIDs: confirmedMemberUserIDs,
                                         isThread: isThread),
              let expectedBotUserID,
              let newest = rows.last(where: { !$0.item.isOwn && $0.item.eventID != nil && !$0.item.isRedacted }),
              newest.item.sender == expectedBotUserID,
              newest.item.botAPI?.rich != nil else { return nil }
        return newest.id
    }

    /// The page a `link_preview: {mode: "url"}` asks to preview, when it may
    /// leave the device as a homeserver preview (`LinkPolicy.firstPreviewURL`)
    /// and could open. Nil for `off`, which is also the default.
    public var previewURL: URL? {
        guard case let .url(url) = linkPreview, Self.opens(url) else { return nil }
        return LinkPolicy.firstPreviewURL(in: url.absoluteString)
    }
}
