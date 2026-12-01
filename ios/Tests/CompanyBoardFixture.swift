import Foundation
@testable import AtumNativeAPI

/// Synthetic company board answers in the Shell's shapes (`atum.company-board/1` and `1.1`).
enum BoardFixture {
    static let company = "11111111-1111-4111-8111-111111111111"
    static let otherCompany = "99999999-9999-4999-8999-999999999999"
    static let board = "22222222-2222-4222-8222-222222222222"
    static let cardA = "33333333-3333-4333-8333-333333333331"
    static let cardB = "33333333-3333-4333-8333-333333333332"
    static let cardC = "33333333-3333-4333-8333-333333333333"
    static let channel = "44444444-4444-4444-8444-444444444444"
    static let cos = "55555555-5555-4555-8555-555555555555"
    static let event = "66666666-6666-4666-8666-666666666666"
    static let request = "77777777-7777-4777-8777-777777777777"
    static let file = "88888888-8888-4888-8888-888888888888"
    static let me = String(repeating: "M", count: 43)
    static let other = String(repeating: "O", count: 43)
    static let third = String(repeating: "T", count: 43)

    struct Card {
        var id = BoardFixture.cardA
        var companyID = BoardFixture.company
        var boardID = BoardFixture.board
        var revision = 3
        var title = "Ship the board"
        var status = "to_do"
        var owners: [String] = []
        var primary: String?
        var participants: [String] = []
        var canEdit = true
        var canAccept = false
        var origin = "human"
        var v11 = true
        var due: String? = nil
        var conversation = false
        var archived = false
        var checklist = "[]"
        var attachments = "[]"
        var extraField: String? = nil
        var dropChecklist = false
    }

    static func quoted(_ values: [String]) -> String {
        "[" + values.map { "\"\($0)\"" }.joined(separator: ",") + "]"
    }

    static func actor(_ origin: String) -> String {
        origin == "cos" ? #"{"kind":"cos","agentPrincipal":"\#(cos)"}"# : #"{"kind":"human","memberRef":"\#(me)"}"#
    }

    static func cardJSON(_ card: Card = Card()) -> String {
        var fields = [
            #""schemaVersion":1"#,
            #""companyId":"\#(card.companyID)""#,
            #""boardId":"\#(card.boardID)""#,
            #""cardId":"\#(card.id)""#,
            #""displayKey":"tsk_\#(card.id.replacingOccurrences(of: "-", with: "").prefix(12))""#,
            #""revision":\#(card.revision)"#,
            #""title":"\#(card.title)""#,
            #""description":"Line one""#,
            #""status":"\#(card.status)""#,
            #""accepted":\#(card.status != "suggested")"#,
            #""owners":\#(quoted(card.owners))"#,
            #""primaryOwner":\#(card.primary.map { "\"\($0)\"" } ?? "null")"#,
            #""participants":\#(quoted(card.participants))"#,
            #""due":\#(card.due ?? "null")"#,
            #""projectId":null"#,
            #""citations":[]"#,
            #""conversation":\#(card.conversation ? #"{"channelId":"\#(channel)","threadRootEventId":"$root:atum.example"}"# : "null")"#,
            #""publicationScope":{"kind":"company"}"#,
            #""fieldProvenance":{}"#,
            #""origin":"\#(card.origin)""#,
            #""createdBy":\#(actor(card.origin))"#,
            #""createdAt":"2026-11-30T10:00:00Z""#,
            #""updatedBy":\#(actor("human"))"#,
            #""updatedAt":"2026-12-01T08:30:00.123Z""#,
            #""archived":\#(card.archived)"#,
            #""canEdit":\#(card.canEdit)"#,
            #""canPropose":true"#,
            #""canAccept":\#(card.canAccept)"#,
            #""canArchive":\#(card.canEdit)"#,
            #""canUndo":false"#
        ]
        if card.v11 {
            fields += [#""priority":"high""#, #""attachments":\#(card.attachments)"#, #""extensionProvenance":{}"#]
            if !card.dropChecklist { fields.append(#""checklist":\#(card.checklist)"#) }
        }
        if let extra = card.extraField { fields.append(extra) }
        return "{" + fields.joined(separator: ",") + "}"
    }

    static func checklistItem(done: Bool, order: Int) -> String {
        let id = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa\(order)"
        return done
            ? #"{"itemId":"\#(id)","text":"Step \#(order)","done":true,"order":\#(order),"completedBy":\#(actor("human")),"completedAt":"2026-12-01T09:00:00Z"}"#
            : #"{"itemId":"\#(id)","text":"Step \#(order)","done":false,"order":\#(order),"completedBy":null,"completedAt":null}"#
    }

    static func attachment(company: String = BoardFixture.company) -> String {
        #"{"attachmentId":"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb","file":{"v":2,"company_id":"\#(company)","audience":{"kind":"channel","channel_id":"\#(channel)","visibility":"public"},"file_id":"\#(file)","revision":1,"name":"Plan.pdf","content_type":"application/pdf","size":2048,"sha256":"\#(String(repeating: "a", count: 64))"},"addedBy":\#(actor("human")),"addedAt":"2026-12-01T09:00:00Z"}"#
    }

    static func pageJSON(_ cards: [Card], company: String = BoardFixture.company, next: String? = nil,
                         revision: Int = 9,
                         columns: String = #"["suggested","to_do","in_progress","blocked","done"]"#) -> String {
        #"{"schemaVersion":1,"board":{"schemaVersion":1,"companyId":"\#(company)","boardId":"\#(board)","revision":\#(revision),"columns":\#(columns)},"cards":[\#(cards.map(cardJSON).joined(separator: ","))],"nextCursor":\#(next.map { "\"\($0)\"" } ?? "null")}"#
    }

    static func activityJSON(card: String = BoardFixture.cardA, company: String = BoardFixture.company,
                             eventID: String = BoardFixture.event, at: String = "2026-12-01T09:00:00Z",
                             next: String? = nil) -> String {
        let change = #"{"field":"status","before":{"field":"status","value":"to_do"},"after":{"field":"status","value":"done"},"provenance":{}}"#
        let event = #"{"schemaVersion":1,"eventId":"\#(eventID)","companyId":"\#(company)","boardId":"\#(board)","cardId":"\#(card)","cardRevision":4,"requestId":"\#(request)","operation":"patch","origin":"human","actor":\#(actor("human")),"sourceCitations":[{"kind":"board_event","eventId":"\#(eventID)","at":"\#(at)"}],"changes":[\#(change)],"compensatesEventId":null,"completionAuthority":null,"undo":{"state":"unavailable","reason":"superseded"},"at":"\#(at)"}"#
        return #"{"schemaVersion":1,"cardId":"\#(card)","events":[\#(event)],"nextCursor":\#(next.map { "\"\($0)\"" } ?? "null")}"#
    }

    static func appliedJSON(_ card: Card) -> String {
        #"{"schemaVersion":1,"state":"applied","duplicate":false,"eventId":"\#(event)","card":\#(cardJSON(card))}"#
    }

    static func conflictJSON(_ current: Card, expected: Int) -> String {
        #"{"schemaVersion":1,"state":"conflict","reason":"stale_card_revision","cardId":"\#(current.id)","expectedCardRevision":\#(expected),"currentCardRevision":\#(current.revision),"currentCard":\#(cardJSON(current))}"#
    }

    static func decodeCard(_ card: Card = Card()) throws -> CompanyBoardCard {
        try NativeAPI.decode(CompanyBoardCard.self, from: Data(cardJSON(card).utf8))
    }

    static func decodePage(_ cards: [Card], next: String? = nil, revision: Int = 9) throws -> CompanyBoardListPage {
        try NativeAPI.decode(CompanyBoardListPage.self, from: Data(pageJSON(cards, next: next, revision: revision).utf8))
    }

    static func decodeActivity(card: String = BoardFixture.cardA, eventID: String = BoardFixture.event,
                               at: String = "2026-12-01T09:00:00Z", next: String? = nil) throws -> CompanyBoardActivityPage {
        try NativeAPI.decode(CompanyBoardActivityPage.self,
                             from: Data(activityJSON(card: card, eventID: eventID, at: at, next: next).utf8))
    }
}
