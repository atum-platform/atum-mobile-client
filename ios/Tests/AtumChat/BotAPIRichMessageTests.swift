import XCTest
@testable import AtumChat

/// `io.atum.bot_api.rich/1` (bot API 1.2): the shared reader conformance
/// vectors, the sender/room/edit authority the block inherits from
/// `BotAPIMessage.parse`, the strict limits, App Store link holding, the
/// route fragment, reply gating and push controls. Every app here is a
/// synthetic catalog app: nothing names a real one.
final class BotAPIRichMessageTests: XCTestCase {
    private let botUserID = "@app-zephyr:example.test"
    private let botID = "33333333-3333-4333-8333-333333333333"
    private let messageID = 42
    private var authorization: BotAPIMessage.Authorization {
        .init(expectedCatalogBotUserID: botUserID, itemSender: botUserID, roomIsEncrypted: false)
    }

    // MARK: Conformance vectors

    private func conformance() throws -> [String: Any] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "bot-api-rich-v1", withExtension: "json",
                                                  subdirectory: "Fixtures"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func readerVectors() throws -> [[String: Any]] {
        try XCTUnwrap(conformance()["reader_vectors"] as? [[String: Any]])
    }

    func testFixtureDeclaresTheContractThisReaderImplements() throws {
        let fixture = try conformance()
        XCTAssertEqual(fixture["rich_matrix_key"] as? String, BotAPIRichMessage.matrixKey)
        XCTAssertEqual(fixture["rich_matrix_version"] as? String, BotAPIRichMessage.version)
        XCTAssertEqual(fixture["spec_level"] as? String, "atum.bot-api/1.2")
        XCTAssertEqual(try readerVectors().count, 6, "every shared reader vector is exercised")
    }

    func testEverySharedReaderVectorProducesTheGoldenRenderModel() throws {
        for vector in try readerVectors() {
            let name = try XCTUnwrap(vector["name"] as? String)
            let auth = try XCTUnwrap(vector["v1_auth"] as? [String: Any])
            let content = try XCTUnwrap(vector["event_content"] as? [String: Any])
            let parsed = BotAPIRichMessage.parse(
                eventContentJSON: try JSONSerialization.data(withJSONObject: content),
                botID: try XCTUnwrap(auth["botId"] as? String),
                publicMessageID: try XCTUnwrap(auth["publicMessageId"] as? Int))
            if vector["expected"] is NSNull {
                XCTAssertNil(parsed, name)
            } else {
                let expected = try XCTUnwrap(vector["expected"] as? [String: Any], name)
                let model = try XCTUnwrap(parsed, name)
                XCTAssertEqual(encode(model) as NSDictionary, expected as NSDictionary, name)
            }
        }
    }

    /// Through the full app parser, with the v1 block the vector's binding
    /// names: a vector the reader rejects keeps the v1 message, whole.
    func testEveryVectorThroughTheAppParserKeepsTheV1Message() throws {
        for vector in try readerVectors() {
            let name = try XCTUnwrap(vector["name"] as? String)
            let auth = try XCTUnwrap(vector["v1_auth"] as? [String: Any])
            var content = try XCTUnwrap(vector["event_content"] as? [String: Any])
            if content["io.atum.bot_api"] == nil {
                content["io.atum.bot_api"] = ["version": "io.atum.bot_api/1", "bot_id": auth["botId"]!,
                                              "public_message_id": auth["publicMessageId"]!,
                                              "fallback_text": "Fallback"]
            }
            let message = try XCTUnwrap(BotAPIMessage.parse(latestJSON: event(content),
                                                            authorization: authorization), name)
            XCTAssertEqual(message.botID, botID, name)
            XCTAssertEqual(message.publicMessageID, messageID, name)
            XCTAssertEqual(message.rich == nil, vector["expected"] is NSNull, name)
        }
    }

    // MARK: Authority (R1/R2)

    private func richBlock(_ extra: [String: Any] = [:]) -> [String: Any] {
        var block: [String: Any] = ["version": BotAPIRichMessage.version, "bot_id": botID,
                                    "public_message_id": messageID]
        extra.forEach { block[$0.key] = $0.value }
        return block
    }

    private func content(rich: Any? = nil, v1: [String: Any]? = nil, body: String = "Summary ready.",
                         formatted: String? = "<strong>Summary ready.</strong><br>Card fallback tail")
        -> [String: Any] {
        var content: [String: Any] = [
            "msgtype": "m.text", "body": body,
            "io.atum.bot_api": v1 ?? ["version": "io.atum.bot_api/1", "bot_id": botID,
                                      "public_message_id": messageID,
                                      "keyboard": [[["kind": "url", "label": "Legacy",
                                                     "url": "https://panel.zephyr.example/legacy"]]],
                                      "fallback_text": "Summary ready."],
        ]
        if let formatted {
            content["format"] = "org.matrix.custom.html"
            content["formatted_body"] = formatted
        }
        if let rich { content["io.atum.bot_api.rich"] = rich }
        return content
    }

    private func event(_ content: [String: Any], sender: String? = nil) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: ["sender": sender ?? botUserID, "type": "m.room.message",
                                                               "content": content], options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    private func parse(_ content: [String: Any], sender: String? = nil,
                       authorization: BotAPIMessage.Authorization? = nil) throws -> BotAPIMessage? {
        BotAPIMessage.parse(latestJSON: try event(content, sender: sender),
                            authorization: authorization ?? self.authorization)
    }

    private func rich(_ extra: [String: Any]) throws -> BotAPIRichMessage? {
        try parse(content(rich: richBlock(extra)))?.rich
    }

    func testAValidBlockRendersItsCleanTextNeverTheV1FallbackTail() throws {
        let message = try XCTUnwrap(parse(content(rich: richBlock(["text_html": "<em>Clean</em>"]))))
        XCTAssertEqual(message.rich?.text, .html("<em>Clean</em>"))
        XCTAssertEqual(message.displayHTML, "<em>Clean</em>")
        let plain = try XCTUnwrap(parse(content(rich: richBlock())))
        XCTAssertEqual(plain.rich?.text, .plain("Summary ready."))
        XCTAssertNil(plain.displayHTML, "R7: without text_html the bubble draws the plain body")
        XCTAssertEqual(plain.formattedBody, "<strong>Summary ready.</strong><br>Card fallback tail",
                       "the v1 value itself is unchanged")
        let legacy = try XCTUnwrap(parse(content()))
        XCTAssertNil(legacy.rich)
        XCTAssertEqual(legacy.displayHTML, legacy.formattedBody, "no rich block: v1.1 rendering, unchanged")
    }

    func testSpoofedSendersAndEncryptedRoomsGetNoMessageAtAll() throws {
        let valid = content(rich: richBlock(["notify": "silent"]))
        XCTAssertNotNil(try parse(valid))
        XCTAssertNil(try parse(valid, sender: "@mallory:example.test"), "raw event sender must be the catalog bot")
        XCTAssertNil(try parse(valid, authorization: .init(expectedCatalogBotUserID: botUserID,
                                                           itemSender: "@mallory:example.test",
                                                           roomIsEncrypted: false)))
        XCTAssertNil(try parse(valid, authorization: .init(expectedCatalogBotUserID: botUserID,
                                                           itemSender: botUserID, roomIsEncrypted: true)))
        XCTAssertNil(try parse(valid, authorization: .init(expectedCatalogBotUserID: "",
                                                           itemSender: "", roomIsEncrypted: false)))
    }

    func testARichBlockWithoutAV1BlockIsNoBotAPIMessage() throws {
        var bare = content(rich: richBlock())
        bare["io.atum.bot_api"] = nil
        XCTAssertNil(try parse(bare), "R2: the rich block never authenticates itself")
    }

    func testTheBindingMustMatchTheV1BlockExactly() throws {
        XCTAssertNil(try rich(["bot_id": "44444444-4444-4444-8444-444444444444"]))
        XCTAssertNil(try rich(["public_message_id": 43]))
        XCTAssertNil(try rich(["public_message_id": "42"]))
        XCTAssertNil(try rich(["version": "io.atum.bot_api.rich/2"]))
        XCTAssertNotNil(try rich(["bot_id": botID.uppercased()]), "UUIDs compare case-insensitively")
        var block = richBlock()
        block["bot_id"] = nil
        XCTAssertNil(try parse(content(rich: block))?.rich)
        let message = try XCTUnwrap(parse(content(rich: richBlock(["public_message_id": 99]))))
        XCTAssertEqual(message.fallbackText, "Summary ready.", "R2 failure keeps the v1 message")
        XCTAssertEqual(message.keyboard?.first?.first?.label, "Legacy")
    }

    func testAnEditReadsTheReplacementContentOnly() throws {
        let replacement = content(rich: richBlock(["push_preview": "Edited preview"]), body: "Edited")
        var edit = content(rich: richBlock(["push_preview": "Old preview"]), body: "* Edited")
        edit["m.relates_to"] = ["rel_type": "m.replace", "event_id": "$original"]
        edit["m.new_content"] = replacement
        XCTAssertEqual(try parse(edit)?.rich?.pushPreview, "Edited preview")

        var withoutRich = edit
        withoutRich["m.new_content"] = content(body: "Edited")
        let message = try XCTUnwrap(parse(withoutRich))
        XCTAssertNil(message.rich, "an edit never falls back to the old content's rich block")

        var withoutNewContent = edit
        withoutNewContent["m.new_content"] = nil
        XCTAssertNil(try parse(withoutNewContent))
    }

    // MARK: R3–R6

    func testRequiresGatesOnSupportedFeaturesOnly() throws {
        XCTAssertNil(try rich(["requires": ["cards.v2"]]))
        XCTAssertNotNil(try rich(["requires": []]))
        XCTAssertNil(try rich(["requires": ["Bad"]]))
        XCTAssertNil(try rich(["requires": "cards"]))
        let body = try JSONSerialization.data(withJSONObject: content(rich: richBlock(["requires": ["cards.v2"]])))
        XCTAssertNotNil(BotAPIRichMessage.parse(eventContentJSON: body, botID: botID, publicMessageID: messageID,
                                                supportedFeatures: ["cards.v2"]))
    }

    func testUnknownTopLevelKeysAreIgnoredAndUnknownKindsDegradeAlone() throws {
        let parsed = try XCTUnwrap(rich([
            "future_hint": ["anything": true],
            "keyboard": [[["kind": "future_kind", "label": "Open", "url": "https://panel.zephyr.example/a"],
                          ["kind": "reply", "label": "Yes", "text": "Yes please"]]],
            "cards": [["kind": "card", "title": "Kept",
                       "action": ["kind": "future_action", "url": "https://panel.zephyr.example/b"],
                       "buttons": [["kind": "future_kind", "label": "Drop me"]]]],
        ]))
        XCTAssertEqual(parsed.keyboard, [[
            .url(label: "Open", url: URL(string: "https://panel.zephyr.example/a")!),
            .reply(label: "Yes", text: "Yes please"),
        ]])
        XCTAssertEqual(parsed.cards, [.init(title: "Kept", action: .url(URL(string: "https://panel.zephyr.example/b")!))])
        XCTAssertEqual(parsed.layout, .stack)

        let allDegraded = try XCTUnwrap(rich(["cards": [["kind": "future_widget", "title": "x"]],
                                              "layout": "carousel"]))
        XCTAssertEqual(allDegraded.cards, [])
        XCTAssertNil(allDegraded.layout, "a layout over cards that all degraded away is ignored")
        XCTAssertNil(try rich(["cards": [["kind": "Future", "title": "x"]]]),
                     "a kind that is not a lowercase token is malformed, not unknown")
        XCTAssertNil(try rich(["cards": [["title": "No kind"]]]))
        XCTAssertEqual(try rich(["keyboard": [[["kind": "callback", "label": "C", "callback_data": "x"]]]])?.keyboard,
                       [], "a callback button has no URL to fall back to, so it is dropped (never sent)")
    }

    func testMalformedKnownShapesDiscardOnlyTheRichBlock() throws {
        let url = "https://panel.zephyr.example/r"
        func card(_ extra: [String: Any]) -> [String: Any] {
            var value: [String: Any] = ["kind": "card", "title": "T"]
            extra.forEach { value[$0.key] = $0.value }
            return value
        }
        let malformed: [(String, [String: Any])] = [
            ("layout without cards", ["layout": "stack"]),
            ("unknown layout", ["cards": [card([:])], "layout": "grid"]),
            ("too many cards", ["cards": Array(repeating: card([:]), count: 7)]),
            ("too many fields", ["cards": [card(["fields": Array(repeating: ["label": "L", "value": "V"], count: 7)])]]),
            ("empty fields", ["cards": [card(["fields": []])]]),
            ("too many card buttons", ["cards": [card(["buttons": Array(
                repeating: ["kind": "reply", "label": "R", "text": "R"], count: 4)])]]),
            ("unknown card key", ["cards": [card(["image": url])]]),
            ("null optional", ["cards": [card(["subtitle": NSNull()])]]),
            ("unknown tone", ["cards": [card(["badge": ["text": "Ready", "tone": "accent"]])]]),
            ("badge without tone", ["cards": [card(["badge": ["text": "Ready"]])]]),
            ("long title", ["cards": [card(["title": String(repeating: "a", count: 121)])]]),
            ("control char", ["cards": [card(["footer": "a\u{7}b"])]]),
            ("bad card id", ["cards": [card(["id": "has space"])]]),
            ("nine rows", ["keyboard": Array(repeating: [["kind": "reply", "label": "R", "text": "R"]], count: 9)]),
            ("five columns", ["keyboard": [Array(repeating: ["kind": "reply", "label": "R", "text": "R"], count: 5)]]),
            ("empty keyboard", ["keyboard": []]),
            ("empty row", ["keyboard": [[]]]),
            ("http url", ["keyboard": [[["kind": "url", "label": "U", "url": "http://panel.zephyr.example"]]]]),
            ("credentials", ["keyboard": [[["kind": "url", "label": "U", "url": "https://u:p@panel.zephyr.example"]]]]),
            ("long url label", ["keyboard": [[["kind": "url", "label": String(repeating: "é", count: 65), "url": url]]]]),
            ("route without url", ["keyboard": [[["kind": "route", "label": "R", "route_id": "reports"]]]]),
            ("uppercase route", ["keyboard": [[["kind": "route", "label": "R", "route_id": "Reports", "url": url]]]]),
            ("bad start param", ["keyboard": [[["kind": "route", "label": "R", "route_id": "reports",
                                                "start_param": "a/b", "url": url]]]]),
            ("long start param", ["keyboard": [[["kind": "route", "label": "R", "route_id": "reports",
                                                 "start_param": String(repeating: "a", count: 65), "url": url]]]]),
            ("long reply", ["keyboard": [[["kind": "reply", "label": "R", "text": String(repeating: "a", count: 257)]]]]),
            ("reply newline", ["keyboard": [[["kind": "reply", "label": "R", "text": "a\nb"]]]]),
            ("extra button key", ["keyboard": [[["kind": "url", "label": "U", "url": url, "style": "primary"]]]]),
            ("push preview line break", ["push_preview": "Line1\nLine2"]),
            ("long push preview", ["push_preview": String(repeating: "a", count: 161)]),
            ("unknown notify", ["notify": "loud"]),
            ("link preview extra", ["link_preview": ["mode": "off", "url": url]]),
            ("link preview http", ["link_preview": ["mode": "url", "url": "http://panel.zephyr.example"]]),
            ("long html", ["text_html": String(repeating: "a", count: 16_385)]),
            ("empty html", ["text_html": ""]),
        ]
        for (name, extra) in malformed {
            let message = try XCTUnwrap(parse(content(rich: richBlock(extra))), name)
            XCTAssertNil(message.rich, name)
            XCTAssertEqual(message.fallbackText, "Summary ready.", name)
            XCTAssertEqual(message.keyboard?.first?.first?.label, "Legacy", name)
        }
    }

    func testAFullBlockParsesEveryPrimitive() throws {
        let url = "https://panel.zephyr.example/items/i1"
        let parsed = try XCTUnwrap(rich([
            "text_html": "<b>Two options</b>",
            "notify": "silent",
            "push_preview": "Two options available",
            "link_preview": ["mode": "url", "url": "https://docs.zephyr.example/guide"],
            "cards": [
                ["kind": "card", "id": "opt_a", "eyebrow": "Option", "title": "Alpha", "subtitle": "Short",
                 "badge": ["text": "Open", "tone": "warning"], "fields": [["label": "Duration", "value": "30 min"]],
                 "footer": "Updated", "action": ["kind": "route", "route_id": "items", "start_param": "i1", "url": url],
                 "buttons": [["kind": "url", "label": "Guide", "url": "https://docs.zephyr.example/a"]]],
                ["kind": "card", "title": "Beta"],
            ],
        ]))
        XCTAssertEqual(parsed.notify, .silent)
        XCTAssertEqual(parsed.pushPreview, "Two options available")
        XCTAssertEqual(parsed.linkPreview, .url(URL(string: "https://docs.zephyr.example/guide")!))
        XCTAssertEqual(parsed.layout, .carousel, "several cards default to a carousel")
        let first = try XCTUnwrap(parsed.cards.first)
        XCTAssertEqual(first.badge, .init(text: "Open", tone: .warning))
        XCTAssertEqual(first.action, .route(.init(routeID: "items", startParam: "i1", fallbackURL: URL(string: url)!)))
        XCTAssertEqual(first.fields, [.init(label: "Duration", value: "30 min")])
        XCTAssertEqual(parsed.cards[1], .init(title: "Beta"))
        XCTAssertEqual(try rich(["cards": [["kind": "card", "title": "A"], ["kind": "card", "title": "B"]],
                                 "layout": "stack"])?.layout, .stack, "a declared layout wins")
    }

    // MARK: R5 display policy (App Store 3.1.1 / 3.1.3(b))

    /// Every route below is declared launchable, so only the commerce and
    /// purchase holds can hide one here.
    private let replies = BotAPIRichMessage.DisplayContext(
        purchaseRouteID: "store", acceptsReplies: true,
        launchableRouteIDs: ["items", "top_up", "plans", "store", "billing"])

    func testHeldPaymentPagesAndCommerceRoutesAreNeverDrawn() throws {
        let page = URL(string: "https://panel.zephyr.example/items")!
        let held: [BotAPIRichMessage.Button] = [
            .url(label: "Pay", url: URL(string: "https://checkout.stripe.com/c/pay")!),
            .url(label: "Pay", url: URL(string: "https://pay.payos.vn/web/x")!),
            .url(label: "Prices", url: URL(string: "https://panel.zephyr.example/pricing")!),
            .route(label: "Top up", target: .init(routeID: "top_up", startParam: nil, fallbackURL: page)),
            .route(label: "Plans", target: .init(routeID: "plans", startParam: nil, fallbackURL: page)),
            .route(label: "Store", target: .init(routeID: "store", startParam: nil, fallbackURL: page)),
            .route(label: "Items", target: .init(routeID: "items", startParam: nil,
                                                 fallbackURL: URL(string: "https://panel.zephyr.example/checkout")!)),
        ]
        for button in held {
            XCTAssertEqual(BotAPIRichMessage.availability(of: button, in: replies), .hidden, button.label)
        }
        let open: [BotAPIRichMessage.Button] = [
            .url(label: "Guide", url: URL(string: "https://docs.zephyr.example/guide")!),
            .route(label: "Items", target: .init(routeID: "items", startParam: "i1", fallbackURL: page)),
            .reply(label: "Yes", text: "Yes"),
        ]
        for button in open {
            XCTAssertEqual(BotAPIRichMessage.availability(of: button, in: replies), .enabled, button.label)
        }
        let rich = BotAPIRichMessage(text: .plain("x"), keyboard: [held, [open[0]]])
        XCTAssertEqual(rich.visibleKeyboard(in: replies), [[.init(button: open[0], isEnabled: true)]],
                       "a row of held buttons disappears")
    }

    func testReplyButtonsAreDisabledOutsideTheNewestBotMessage() {
        let old = BotAPIRichMessage.DisplayContext(purchaseRouteID: nil, acceptsReplies: false)
        let reply = BotAPIRichMessage.Button.reply(label: "Yes", text: "Yes")
        XCTAssertEqual(BotAPIRichMessage.availability(of: reply, in: old), .disabled)
        XCTAssertEqual(BotAPIRichMessage.visible([reply], in: old), [.init(button: reply, isEnabled: false)])
    }

    func testAHeldCardActionLeavesTheCardUntappable() {
        let page = URL(string: "https://panel.zephyr.example/items")!
        let held = BotAPIRichMessage.Card(title: "T", action: .route(.init(routeID: "billing", startParam: nil,
                                                                         fallbackURL: page)))
        XCTAssertNil(BotAPIRichMessage.visibleAction(of: held, in: replies))
        let payment = BotAPIRichMessage.Card(title: "T", action: .url(URL(string: "https://buy.stripe.com/x")!))
        XCTAssertNil(BotAPIRichMessage.visibleAction(of: payment, in: replies))
        let fine = BotAPIRichMessage.Card(title: "T", action: .url(page))
        XCTAssertEqual(BotAPIRichMessage.visibleAction(of: fine, in: replies), .url(page))
    }

    func testRoutesNeedTheChatsOwnAppToBeKnown() {
        let page = URL(string: "https://panel.zephyr.example/items")!
        let route = BotAPIRichMessage.RouteTarget(routeID: "items", startParam: nil, fallbackURL: page)
        let unknown = BotAPIRichMessage.DisplayContext(purchaseRouteID: nil, acceptsReplies: false, knowsApp: false)
        XCTAssertEqual(BotAPIRichMessage.availability(of: .route(label: "Items", target: route), in: unknown), .hidden)
        XCTAssertNil(BotAPIRichMessage.visibleAction(of: .init(title: "T", action: .route(route)), in: unknown))
        XCTAssertEqual(BotAPIRichMessage.availability(of: .url(label: "Items", url: page), in: unknown), .enabled)
        let unknownDeclared = BotAPIRichMessage.DisplayContext(purchaseRouteID: nil, acceptsReplies: false,
                                                               knowsApp: false, launchableRouteIDs: ["items"])
        XCTAssertFalse(BotAPIRichMessage.opens(route, in: unknownDeclared), "another app's routes never draw")
    }

    /// The iOS reviewed-route allow-list: a route is drawn only when the
    /// app's held manifest declares it launchable. No manifest held yet
    /// draws nothing; the commerce hold still applies to declared routes.
    func testRoutesNeedTheHeldManifestToDeclareThem() {
        let page = URL(string: "https://panel.zephyr.example/items")!
        let items = BotAPIRichMessage.RouteTarget(routeID: "items", startParam: "i1", fallbackURL: page)
        let button = BotAPIRichMessage.Button.route(label: "Items", target: items)
        let card = BotAPIRichMessage.Card(title: "T", action: .route(items))
        func context(_ ids: Set<String>) -> BotAPIRichMessage.DisplayContext {
            .init(purchaseRouteID: "store", acceptsReplies: true, launchableRouteIDs: ids)
        }

        let noManifest = BotAPIRichMessage.DisplayContext(purchaseRouteID: "store", acceptsReplies: true)
        XCTAssertEqual(noManifest.launchableRouteIDs, [], "fail closed by default")
        XCTAssertEqual(BotAPIRichMessage.availability(of: button, in: noManifest), .hidden)
        XCTAssertNil(BotAPIRichMessage.visibleAction(of: card, in: noManifest))

        let undeclared = context(["readings"])
        XCTAssertEqual(BotAPIRichMessage.availability(of: button, in: undeclared), .hidden)
        XCTAssertNil(BotAPIRichMessage.visibleAction(of: card, in: undeclared))
        XCTAssertEqual(BotAPIRichMessage(text: .plain("x"), keyboard: [[button]]).visibleKeyboard(in: undeclared), [])

        let declared = context(["items", "readings"])
        XCTAssertEqual(BotAPIRichMessage.availability(of: button, in: declared), .enabled)
        XCTAssertEqual(BotAPIRichMessage.visibleAction(of: card, in: declared), .route(items))

        for held in ["store", "top_up", "billing"] {
            let target = BotAPIRichMessage.RouteTarget(routeID: held, startParam: nil, fallbackURL: page)
            XCTAssertEqual(BotAPIRichMessage.availability(of: .route(label: "H", target: target),
                                                          in: context([held])), .hidden, held)
        }
        let checkout = BotAPIRichMessage.RouteTarget(routeID: "items", startParam: nil,
                                                     fallbackURL: URL(string: "https://panel.zephyr.example/checkout")!)
        XCTAssertFalse(BotAPIRichMessage.opens(checkout, in: declared), "a checkout fallback still holds the route")
        let paymentFallback = BotAPIRichMessage.RouteTarget(routeID: "items", startParam: nil,
                                                            fallbackURL: URL(string: "https://checkout.stripe.com/c/pay")!)
        XCTAssertFalse(BotAPIRichMessage.opens(paymentFallback, in: declared), "a payment-host fallback holds too")
        XCTAssertEqual(BotAPIRichMessage.availability(of: .url(label: "Items", url: page), in: noManifest), .enabled,
                       "url buttons are unchanged")
    }

    /// Regression (round 2 review): a reviewed, launchable route whose
    /// fallback page sits on the app's own registered host is still drawn;
    /// the fallback is never opened, so the registered-host link hold does
    /// not apply to it. Commerce-path and payment-host fallbacks still hide.
    func testARouteWithAFallbackOnTheRegisteredAppHostIsDrawn() {
        LinkPolicy.appOrigins.record(origin: URL(string: "https://own-host.rr-rich.example")!,
                                     commerceRoutePaths: ["/wallet"], reviewedRoutePaths: ["/items"])
        let context = BotAPIRichMessage.DisplayContext(purchaseRouteID: nil, acceptsReplies: true,
                                                       launchableRouteIDs: ["items"])
        let own = URL(string: "https://own-host.rr-rich.example/items/1")!
        XCTAssertEqual(LinkPolicy.decision(for: own), .hold, "the link itself is held")
        let target = BotAPIRichMessage.RouteTarget(routeID: "items", startParam: "i1", fallbackURL: own)
        XCTAssertEqual(BotAPIRichMessage.availability(of: .route(label: "Items", target: target), in: context), .enabled)
        XCTAssertEqual(BotAPIRichMessage.visibleAction(of: .init(title: "T", action: .route(target)), in: context),
                       .route(target))
        for held in ["https://own-host.rr-rich.example/wallet/top", "https://own-host.rr-rich.example/checkout",
                     "https://pay.payos.vn/web/x", "http://own-host.rr-rich.example/items/1"] {
            let target = BotAPIRichMessage.RouteTarget(routeID: "items", startParam: nil, fallbackURL: URL(string: held)!)
            XCTAssertEqual(BotAPIRichMessage.availability(of: .route(label: "Items", target: target), in: context),
                           .hidden, held)
        }
        XCTAssertEqual(BotAPIRichMessage.availability(of: .url(label: "Items", url: own), in: context), .hidden,
                       "a url button to the app host stays held")
    }

    func testLinkPreviewURLIsOffByDefaultAndNeverAPaymentPage() {
        XCTAssertNil(BotAPIRichMessage(text: .plain("x")).previewURL)
        let guide = URL(string: "https://docs.zephyr.example/guide")!
        XCTAssertEqual(BotAPIRichMessage(text: .plain("x"), linkPreview: .url(guide)).previewURL, guide)
        XCTAssertNil(BotAPIRichMessage(text: .plain("x"),
                                       linkPreview: .url(URL(string: "https://checkout.stripe.com/x")!)).previewURL)
    }

    // MARK: R7 route fragment

    func testStartParamIsAClientFragmentOnTheSignedLaunchOnly() throws {
        let signed = URL(string: "https://panel.zephyr.example/atum/launch?code=abc123")!
        XCTAssertEqual(BotAPIRichMessage.launchURL(signed, startParam: nil), signed)
        let target = try XCTUnwrap(BotAPIRichMessage.launchURL(signed, startParam: "rep_9k2m"))
        XCTAssertEqual(target.absoluteString, "https://panel.zephyr.example/atum/launch?code=abc123#atum_start_param=rep_9k2m")
        XCTAssertEqual(URLComponents(url: target, resolvingAgainstBaseURL: false)?.query, "code=abc123",
                       "the signed query is untouched")
        XCTAssertNil(BotAPIRichMessage.launchURL(URL(string: "https://panel.zephyr.example/l?code=a#x")!,
                                                 startParam: "p"))
        XCTAssertNil(BotAPIRichMessage.launchURL(URL(string: "http://panel.zephyr.example/l?code=a")!,
                                                 startParam: "p"))
        XCTAssertNil(BotAPIRichMessage.launchURL(signed, startParam: "a&b=c"))
    }

    // MARK: Reply gating

    func testOnlyTheNewestIncomingRichMessageInABotChatAcceptsReplies() {
        let context = RoomContext(kind: .appBot, ownUserID: F.me, agentUserIDs: [botUserID])
        func bot(_ id: String, rich: Bool, minute: Int) -> ChatItem {
            var item = F.text(id, from: botUserID, minute: minute, agents: [botUserID])
            item.botAPI = BotAPIMessage(botID: botID, publicMessageID: minute + 1,
                                        rich: rich ? BotAPIRichMessage(text: .plain("x")) : nil)
            return item
        }
        let rows = Projection.rows([bot("a", rich: true, minute: 1), bot("b", rich: true, minute: 2),
                                    F.mine("m", minute: 3)], context: context, options: .s1)
        XCTAssertEqual(BotAPIRichMessage.replyRowID(in: rows, kind: .appBot, ownUserID: F.me,
                                                    expectedBotUserID: botUserID,
                                                    confirmedMemberUserIDs: [F.me, botUserID]), "b",
                       "my own later message does not retire the bot's prompt")
        XCTAssertEqual(BotAPIRichMessage.replyRowID(in: rows, kind: .appBot, ownUserID: F.me,
                                                    expectedBotUserID: botUserID,
                                                    confirmedMemberUserIDs: [botUserID]), "b",
                       "peer-only confirmed hero list is accepted when it contains only the exact bot")
        XCTAssertNil(BotAPIRichMessage.replyRowID(in: rows, kind: .appBot, ownUserID: F.me,
                                                  expectedBotUserID: botUserID,
                                                  confirmedMemberUserIDs: nil),
                     "fail closed while room membership is unconfirmed")
        XCTAssertNil(BotAPIRichMessage.replyRowID(in: rows, kind: .appBot, ownUserID: F.me,
                                                  expectedBotUserID: botUserID,
                                                  confirmedMemberUserIDs: [F.me, botUserID, "@third:example.invalid"]),
                     "a former DM with a third member never enables reply buttons")
        XCTAssertNil(BotAPIRichMessage.replyRowID(in: rows, kind: .appBot, ownUserID: F.me,
                                                  expectedBotUserID: botUserID,
                                                  confirmedMemberUserIDs: [F.me, botUserID],
                                                  isThread: true),
                     "threads never enable reply buttons")
        XCTAssertNil(BotAPIRichMessage.replyRowID(in: rows, kind: .group, ownUserID: F.me,
                                                  expectedBotUserID: botUserID,
                                                  confirmedMemberUserIDs: [F.me, botUserID]),
                     "only a one-to-one bot chat")
        let later = Projection.rows([bot("a", rich: true, minute: 1), bot("c", rich: false, minute: 2)],
                                    context: context, options: .s1)
        XCTAssertNil(BotAPIRichMessage.replyRowID(in: later, kind: .appBot, ownUserID: F.me,
                                                  expectedBotUserID: botUserID,
                                                  confirmedMemberUserIDs: [F.me, botUserID]),
                     "a newer bot message retires replies")
    }

    func testABotReplySendsWithoutTouchingTheDraftOrReplyTarget() {
        var core = ConversationCore(context: RoomContext(kind: .appBot, ownUserID: F.me, agentUserIDs: [botUserID]))
        _ = core.attached(now: F.at(0))
        core.draft = "half-typed"
        XCTAssertEqual(core.sendBotReply("  Explain this  "), [.sendBotReply(text: "Explain this")])
        XCTAssertEqual(core.draft, "half-typed")
        XCTAssertEqual(core.sendBotReply("   "), [])
        core.detached()
        XCTAssertEqual(core.sendBotReply("Later", now: F.at(1)), [])
        XCTAssertEqual(core.pendingSends.map(\.text), ["Later"], "held like any send while detached")
        XCTAssertEqual(core.pendingSends.map(\.isBotReply), [true], "bot-reply constraint survives holding")
        XCTAssertEqual(core.attached(now: F.at(2)), [.sendBotReply(text: "Later")],
                       "reattach in the same bot DM keeps .sendBotReply for dispatch re-verification")
    }

    func testDetachedBotReplyIsDroppedWhenRoomTransitionsToGroupBeforeReattach() {
        var core = ConversationCore(context: RoomContext(kind: .appBot, ownUserID: F.me, agentUserIDs: [botUserID]))
        _ = core.attached(now: F.at(0))
        core.draft = "my draft"
        core.detached()
        XCTAssertEqual(core.sendBotReply("Private bot prompt", now: F.at(1)), [])
        XCTAssertEqual(core.pendingSends.count, 1)

        // Room membership refresh reclassifies the former DM as a group before reattach.
        core.updateContext(RoomContext(kind: .group, ownUserID: F.me), replacingMapping: true)
        XCTAssertTrue(core.pendingSends.isEmpty, "held bot replies are purged on group transition")
        XCTAssertEqual(core.attached(now: F.at(2)), [], "reattach must never flush a held bot reply into a group")
        XCTAssertEqual(core.draft, "my draft", "sensitive bot reply text must not leak into a group composer")
        XCTAssertEqual(core.requeue(text: "Private bot prompt", replyToEventID: nil, isBotReply: true, now: F.at(3)), [],
                       "in-flight bot reply requeue after group transition is also dropped")
    }

    // MARK: R6 push controls

    private func pushEvent(_ extra: [String: Any], sender: String? = nil) throws -> String {
        try event(content(rich: richBlock(extra)), sender: sender)
    }

    func testVerifiedBotPushControlsRequireTheRecordedBotInAPlainRoom() throws {
        let raw = try pushEvent(["notify": "silent", "push_preview": "Report ready"])
        XCTAssertEqual(BotAPIPushControls.verified(eventJSON: raw, sender: botUserID,
                                                   expectedCatalogBotUserID: botUserID, roomIsEncrypted: false),
                       .init(senderID: botUserID, silent: true, preview: "Report ready"))
        XCTAssertNil(BotAPIPushControls.verified(eventJSON: raw, sender: botUserID,
                                                 expectedCatalogBotUserID: botUserID, roomIsEncrypted: true))
        XCTAssertNil(BotAPIPushControls.verified(eventJSON: raw, sender: botUserID,
                                                 expectedCatalogBotUserID: botUserID, roomIsEncrypted: nil),
                     "an unknown encryption state is refused")
        XCTAssertNil(BotAPIPushControls.verified(eventJSON: raw, sender: botUserID,
                                                 expectedCatalogBotUserID: nil, roomIsEncrypted: false))
        XCTAssertNil(BotAPIPushControls.verified(eventJSON: raw, sender: "@mallory:example.test",
                                                 expectedCatalogBotUserID: botUserID, roomIsEncrypted: false))
        let spoofed = try pushEvent(["notify": "silent", "push_preview": "Fake"], sender: "@mallory:example.test")
        XCTAssertNil(BotAPIPushControls.verified(eventJSON: spoofed, sender: botUserID,
                                                 expectedCatalogBotUserID: botUserID, roomIsEncrypted: false),
                     "the raw event's own sender is checked too")
        XCTAssertNil(BotAPIPushControls.verified(eventJSON: try pushEvent([:]), sender: botUserID,
                                                 expectedCatalogBotUserID: botUserID, roomIsEncrypted: false),
                     "no controls asked for")
    }

    private let copy = RichPushPresentation.Copy(generic: "New message", unnamed: "Atum user", image: "Photo")
    private func push(_ kind: RichPushItem.Kind = .text("Body"), sender: String? = nil,
                      name: String? = "Zephyr") -> RichPushItem {
        .init(senderID: sender ?? botUserID, senderName: name, roomName: nil, isDirect: true, kind: kind)
    }

    func testSilentControlsMakeTheAlertPassiveAndPreviewReplacesTheBody() {
        let controls = BotAPIPushControls(senderID: botUserID, silent: true, preview: "Report ready")
        guard case let .content(content) = RichPushPresentation.map(push(), ownUserID: F.me, copy: copy,
                                                                    botControls: controls) else {
            return XCTFail("missing content")
        }
        XCTAssertEqual(content.body, "Report ready")
        XCTAssertEqual(content.title, "Zephyr")
        XCTAssertEqual(content.interruption, .passive)

        let loud = BotAPIPushControls(senderID: botUserID, silent: false, preview: "New snapshot ready")
        guard case let .content(photo) = RichPushPresentation.map(push(.image), ownUserID: F.me, copy: copy,
                                                                  botControls: loud) else {
            return XCTFail("missing content")
        }
        XCTAssertEqual(photo.body, "New snapshot ready")
        XCTAssertEqual(photo.interruption, .active)
    }

    func testControlsNeverApplyToAnotherSenderOrUnsuppressAnything() {
        let controls = BotAPIPushControls(senderID: botUserID, silent: true, preview: "Injected")
        guard case let .content(other) = RichPushPresentation.map(push(sender: "@mai:example.test", name: "Mai"),
                                                                  ownUserID: F.me, copy: copy,
                                                                  botControls: controls) else {
            return XCTFail("missing content")
        }
        XCTAssertEqual(other.body, "Body")
        XCTAssertEqual(other.interruption, .active)
        XCTAssertEqual(RichPushPresentation.map(push(), ownUserID: botUserID, copy: copy, botControls: controls),
                       .suppress, "a self message stays suppressed")
        XCTAssertEqual(RichPushPresentation.map(push(.unsupported), ownUserID: F.me, copy: copy,
                                                botControls: controls), .passiveGeneric,
                       "a generic alert goes quiet but never gains the preview text")
        XCTAssertEqual(RichPushPresentation.map(push(), ownUserID: F.me, copy: copy,
                                                ignoredUserIDs: [botUserID], botControls: controls), .suppress)
    }

    func testTheDirectoryNamesTheBotOnlyForThisAccountsAppChats() {
        let directory = NotificationRoomDirectory(ownUserID: F.me, rooms: [
            "!app:example.test": .init(kind: .appBot, botUserID: botUserID),
            "!assistant:example.test": .init(kind: .assistant, botUserID: botUserID),
            "!bad:example.test": .init(kind: .appBot, botUserID: "not-a-user"),
        ])
        XCTAssertEqual(directory.catalogBotUserID(roomID: "!app:example.test", ownUserID: F.me), botUserID)
        XCTAssertNil(directory.catalogBotUserID(roomID: "!app:example.test", ownUserID: "@other:example.test"))
        XCTAssertNil(directory.catalogBotUserID(roomID: "!assistant:example.test", ownUserID: F.me))
        XCTAssertNil(directory.catalogBotUserID(roomID: "!bad:example.test", ownUserID: F.me))
        XCTAssertNil(directory.catalogBotUserID(roomID: "!missing:example.test", ownUserID: F.me))
        let old = try? JSONDecoder().decode(NotificationRoomEntry.self, from: Data(#"{"kind":"appBot"}"#.utf8))
        XCTAssertEqual(old, .init(kind: .appBot), "a directory written before the field still decodes")
    }

    // MARK: Golden render model encoding (mirrors the TypeScript reader's output)

    private func encode(_ rich: BotAPIRichMessage) -> [String: Any] {
        let text: [String: Any] = switch rich.text {
        case let .html(html): ["kind": "html", "html": html]
        case let .plain(body): ["kind": "plain", "body": body]
        }
        let linkPreview: [String: Any] = switch rich.linkPreview {
        case .off: ["mode": "off"]
        case let .url(url): ["mode": "url", "url": url.absoluteString]
        }
        return [
            "text": text,
            "cards": rich.cards.map(encode),
            "layout": rich.layout?.rawValue ?? NSNull(),
            "keyboard": rich.keyboard.map { $0.map(encode) },
            "notify": rich.notify.rawValue,
            "pushPreview": rich.pushPreview ?? NSNull(),
            "linkPreview": linkPreview,
        ]
    }

    private func encode(_ card: BotAPIRichMessage.Card) -> [String: Any] {
        var value: [String: Any] = ["kind": "card", "title": card.title]
        if let id = card.id { value["id"] = id }
        if let eyebrow = card.eyebrow { value["eyebrow"] = eyebrow }
        if let subtitle = card.subtitle { value["subtitle"] = subtitle }
        if !card.fields.isEmpty { value["fields"] = card.fields.map { ["label": $0.label, "value": $0.value] } }
        if let badge = card.badge { value["badge"] = ["text": badge.text, "tone": badge.tone.rawValue] }
        if let footer = card.footer { value["footer"] = footer }
        switch card.action {
        case let .url(url)?: value["action"] = ["kind": "url", "url": url.absoluteString]
        case let .route(target)?: value["action"] = encode(target, kind: "route")
        case nil: break
        }
        if !card.buttons.isEmpty { value["buttons"] = card.buttons.map(encode) }
        return value
    }

    private func encode(_ button: BotAPIRichMessage.Button) -> [String: Any] {
        switch button {
        case let .url(label, url): ["kind": "url", "label": label, "url": url.absoluteString]
        case let .route(label, target): encode(target, kind: "route").merging(["label": label]) { $1 }
        case let .reply(label, text): ["kind": "reply", "label": label, "text": text]
        }
    }

    private func encode(_ target: BotAPIRichMessage.RouteTarget, kind: String) -> [String: Any] {
        var value: [String: Any] = ["kind": kind, "route_id": target.routeID, "url": target.fallbackURL.absoluteString]
        if let startParam = target.startParam { value["start_param"] = startParam }
        return value
    }
}
