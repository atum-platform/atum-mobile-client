#if DEBUG
import AtumNativeAPI
import Foundation

/// `-AtumScriptedBoard`: a synthetic company board for simulator captures of the
/// phone board with no server. Every answer is built in the Shell's own JSON
/// shape and decoded by the production decoder, so the screens show exactly
/// what a real answer would. Edits apply at once and are probed; the card
/// "Edited elsewhere" answers its first edit with a stale-revision conflict.
/// Synthetic names only. Debug builds only (Release excludes `Scripted*.swift`).
@MainActor
final class ScriptedCompanyBoard: CompanyBoardAPI {
    static var enabled: Bool { ProcessInfo.processInfo.arguments.contains("-AtumScriptedBoard") }

    static let companyID = "00000000-0000-4000-8000-0000000b0a4d"
    static let boardID = "00000000-0000-4000-8000-0000000b0a4e"
    static let me = "AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE"
    static let mai = "AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI"
    static let bao = "AwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwM"

    static func members(meName: String) -> [CompanyMemberRow] {
        [CompanyMemberRow(id: me, name: meName, handle: "ban", role: "owner", state: nil, isSelf: true, isAdmin: true),
         CompanyMemberRow(id: mai, name: "Mai", handle: "mai", role: "member", state: nil, isSelf: false),
         CompanyMemberRow(id: bao, name: "Bảo", handle: "bao", role: "member", state: nil, isSelf: false)]
    }

    private struct Card {
        var id: String
        var title: String
        var status: String
        var owners: [String] = []
        var revision = 2
        var description: String?
        var due: String?
        var checklist: [(String, Bool)] = []
        var attachment: String?
        var priority = "normal"
        var origin = "human"
        var conflictOnce = false
    }

    private var cards: [Card]

    init() {
        func day(_ offset: Int) -> String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "Asia/Ho_Chi_Minh")
            formatter.dateFormat = "yyyy-MM-dd"
            return formatter.string(from: Date().addingTimeInterval(Double(offset) * 86_400))
        }
        func due(_ offset: Int) -> String {
            #"{"kind":"date","date":"\#(day(offset))","timeZone":"Asia/Ho_Chi_Minh","originalText":"soon"}"#
        }
        cards = [
            Card(id: "00000000-0000-4000-8000-00000000c001", title: "Follow up with the printer about the invoice",
                 status: "suggested", origin: "cos"),
            Card(id: "00000000-0000-4000-8000-00000000c002", title: "Draft the launch post", status: "to_do",
                 owners: [Self.mai], description: "A short post for the community: what is new and why it matters.",
                 due: due(2), checklist: [("Outline", true), ("First draft", false), ("Review", false)],
                 priority: "high"),
            Card(id: "00000000-0000-4000-8000-00000000c003", title: "Collect three customer quotes", status: "to_do"),
            Card(id: "00000000-0000-4000-8000-00000000c004", title: "Edited elsewhere", status: "to_do",
                 conflictOnce: true),
            Card(id: "00000000-0000-4000-8000-00000000c005", title: "Rewrite the pricing page", status: "in_progress",
                 owners: [Self.me], description: "Plain words, one plan per row.", due: due(-1),
                 attachment: "Pricing notes.pdf"),
            Card(id: "00000000-0000-4000-8000-00000000c006", title: "Move the domain to the new registrar",
                 status: "blocked", owners: [Self.bao], description: "Waiting for the transfer code."),
            Card(id: "00000000-0000-4000-8000-00000000c007", title: "Kickoff call notes", status: "done",
                 owners: [Self.me, Self.mai]),
        ]
    }

    // MARK: CompanyBoardAPI

    func companyBoardPage(companyID: String, cursor: String?, ownerMemberRef: String?,
                          profile: CompanyBoardProfile) async throws -> (CompanyBoardListPage, CompanyBoardProfile) {
        let visible = cards.filter { ownerMemberRef == nil || $0.owners.contains(ownerMemberRef!) }
        let json = #"{"schemaVersion":1,"board":{"schemaVersion":1,"companyId":"\#(Self.companyID)","boardId":"\#(Self.boardID)","revision":7,"columns":["suggested","to_do","in_progress","blocked","done"]},"cards":[\#(visible.map(Self.json).joined(separator: ","))],"nextCursor":null}"#
        return (try NativeAPI.decode(CompanyBoardListPage.self, from: Data(json.utf8)), .v1_1)
    }

    func companyBoardCard(companyID: String, cardID: String,
                          profile: CompanyBoardProfile) async throws -> CompanyBoardCard {
        guard let card = cards.first(where: { $0.id == cardID }) else { throw CompanyBoardFailure.missing }
        return try NativeAPI.decode(CompanyBoardCard.self, from: Data(Self.json(card).utf8))
    }

    func companyBoardActivity(companyID: String, cardID: String,
                              cursor: String?) async throws -> CompanyBoardActivityPage {
        guard let card = cards.first(where: { $0.id == cardID }) else { throw CompanyBoardFailure.missing }
        let created = Self.event(card: card, operation: "create", origin: card.origin, revision: 1,
                                 at: "2026-11-28T03:10:00Z", suffix: "1")
        let updated = Self.event(card: card, operation: "patch", origin: "human", revision: card.revision,
                                 at: "2026-11-30T09:45:00Z", suffix: "2")
        let json = #"{"schemaVersion":1,"cardId":"\#(card.id)","events":[\#(updated),\#(created)],"nextCursor":null}"#
        return try NativeAPI.decode(CompanyBoardActivityPage.self, from: Data(json.utf8))
    }

    func companyBoardCommand(companyID: String, command: CompanyBoardCommand,
                             profile: CompanyBoardProfile) async throws -> CompanyBoardCommandOutcome {
        UITestProbe.append("board \(command.cardID) \(command.change)", to: "team-actions.txt")
        guard let index = cards.firstIndex(where: { $0.id == command.cardID }) else {
            throw CompanyBoardFailure.missing
        }
        if cards[index].conflictOnce {
            cards[index].conflictOnce = false
            cards[index].revision += 1
            cards[index].status = "in_progress"
            return .conflict(current: try NativeAPI.decode(CompanyBoardCard.self,
                                                           from: Data(Self.json(cards[index]).utf8)))
        }
        guard command.expectedRevision == Int64(cards[index].revision) else { return .conflict(current: nil) }
        switch command.change {
        case let .status(status), let .accept(status):
            cards[index].status = status.rawValue
        case let .owners(owners, _, _):
            cards[index].owners = owners
        }
        cards[index].revision += 1
        return .applied(try NativeAPI.decode(CompanyBoardCard.self, from: Data(Self.json(cards[index]).utf8)))
    }

    // MARK: JSON in the Shell's shapes

    private static func actor(_ origin: String) -> String {
        origin == "cos"
            ? #"{"kind":"cos","agentPrincipal":"00000000-0000-4000-8000-0000000c0500"}"#
            : #"{"kind":"human","memberRef":"\#(me)"}"#
    }

    private static func quoted(_ values: [String]) -> String {
        "[" + values.map { "\"\($0)\"" }.joined(separator: ",") + "]"
    }

    private static func escaped(_ text: String) -> String {
        String(data: try! JSONEncoder().encode(text), encoding: .utf8)!
    }

    private static func json(_ card: Card) -> String {
        let checklist = card.checklist.enumerated().map { index, item in
            let id = String(format: "00000000-0000-4000-8000-0000%08d", index + 1)
            return item.1
                ? #"{"itemId":"\#(id)","text":\#(escaped(item.0)),"done":true,"order":\#(index),"completedBy":\#(actor("human")),"completedAt":"2026-11-30T08:00:00Z"}"#
                : #"{"itemId":"\#(id)","text":\#(escaped(item.0)),"done":false,"order":\#(index),"completedBy":null,"completedAt":null}"#
        }
        let attachments = card.attachment.map { name in
            [#"{"attachmentId":"00000000-0000-4000-8000-0000000fa001","file":{"v":2,"company_id":"\#(companyID)","audience":{"kind":"channel","channel_id":"00000000-0000-4000-8000-0000000ca001","visibility":"public"},"file_id":"00000000-0000-4000-8000-0000000f0001","revision":1,"name":\#(escaped(name)),"content_type":"application/pdf","size":184320,"sha256":"\#(String(repeating: "0", count: 64))"},"addedBy":\#(actor("human")),"addedAt":"2026-11-30T08:00:00Z"}"#]
        } ?? []
        let primary = card.owners.first.map { "\"\($0)\"" } ?? "null"
        return "{" + [
            #""schemaVersion":1"#, #""companyId":"\#(companyID)""#, #""boardId":"\#(boardID)""#,
            #""cardId":"\#(card.id)""#,
            #""displayKey":"tsk_\#(card.id.replacingOccurrences(of: "-", with: "").suffix(12))""#,
            #""revision":\#(card.revision)"#, #""title":\#(escaped(card.title))"#,
            #""description":\#(card.description.map(escaped) ?? "null")"#,
            #""status":"\#(card.status)""#, #""accepted":\#(card.status != "suggested")"#,
            #""owners":\#(quoted(card.owners))"#, #""primaryOwner":\#(primary)"#, #""participants":[]"#,
            #""due":\#(card.due ?? "null")"#, #""projectId":null"#, #""citations":[]"#, #""conversation":null"#,
            #""publicationScope":{"kind":"company"}"#, #""fieldProvenance":{}"#,
            #""origin":"\#(card.origin)""#, #""createdBy":\#(actor(card.origin))"#,
            #""createdAt":"2026-11-28T03:10:00Z""#, #""updatedBy":\#(actor("human"))"#,
            #""updatedAt":"2026-11-30T09:45:00Z""#, #""archived":false"#, #""canEdit":true"#,
            #""canPropose":true"#, #""canAccept":\#(card.status == "suggested")"#, #""canArchive":true"#,
            #""canUndo":false"#, #""priority":"\#(card.priority)""#, #""checklist":[\#(checklist.joined(separator: ","))]"#,
            #""attachments":[\#(attachments.joined(separator: ","))]"#, #""extensionProvenance":{}"#,
        ].joined(separator: ",") + "}"
    }

    private static func event(card: Card, operation: String, origin: String, revision: Int, at: String,
                              suffix: String) -> String {
        let eventID = "00000000-0000-4000-8000-" + String(card.id.suffix(4)) + "0000000" + suffix
        let change = #"{"field":"status","before":null,"after":{"field":"status","value":"\#(card.status)"},"provenance":{}}"#
        return #"{"schemaVersion":1,"eventId":"\#(eventID)","companyId":"\#(companyID)","boardId":"\#(boardID)","cardId":"\#(card.id)","cardRevision":\#(revision),"requestId":"\#(eventID)","operation":"\#(operation)","origin":"\#(origin)","actor":\#(actor(origin)),"sourceCitations":[{"kind":"board_event","eventId":"\#(eventID)","at":"\#(at)"}],"changes":[\#(change)],"compensatesEventId":null,"completionAuthority":null,"undo":{"state":"unavailable","reason":"superseded"},"at":"\#(at)"}"#
    }
}
#endif
