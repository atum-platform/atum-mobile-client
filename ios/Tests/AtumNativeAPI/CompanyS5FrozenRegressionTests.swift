import Foundation
import XCTest
@testable import AtumChat
@testable import AtumNativeAPI

/// Frozen v1.0.12 + S5 regression suite (`REQ-TEAMSPACE-SIMPLE-BASE-01` §S5):
/// - Frozen `CompanyPrivateCos` (`1` / `1.1` / `1.2` / `1.3` / `2`) decoders & ensure wire.
/// - Frozen `1.8` `schemaVersion 9` collection pagination contract (zero DM injection).
/// - Simultaneous shared-identity invariants across company channel, owner DM, notifications,
///   Personal chat restore marker isolation, Home roster filtering, and turn-presentation lease.
final class CompanyS5FrozenRegressionTests: XCTestCase {
    private static let companyID = "a1000000-0000-4000-8000-000000000001"
    private static let ownerPrincipal = "a2000000-0000-4000-8000-000000000001"
    private static let incarnation1 = "a3000000-0000-4000-8000-000000000001"
    private static let incarnation2 = "a3000000-0000-4000-8000-000000000002"
    private static let sharedAgentPrincipal = "a4000000-0000-4000-8000-000000000001"
    private static let sharedExecutorID = "a5000000-0000-4000-8000-000000000001"
    private static let sharedHomeID = "a6000000-0000-4000-8000-000000000001"
    private static let defaultChannelID = "a7000000-0000-4000-8000-000000000001"
    private static let channelRoomID = "!channel-general:atum.example"
    private static let ownerDmRoomID = "!owner-cos-dm:atum.example"
    private static let personalRoomID = "!personal-friend:atum.example"
    private static let ownerUserID = "@owner:atum.example"
    private static let sharedBotUserID = "@evelyn_bot:atum.example"
    private static let digest64 = String(repeating: "a", count: 64)

    private func privateCosFixture(_ name: String) throws -> Data {
        let dir = try XCTUnwrap(Bundle.module.url(forResource: "company-private-cos", withExtension: nil))
        return try Data(contentsOf: dir.appendingPathComponent(name))
    }

    // MARK: - 1. Frozen CompanyPrivateCos (1 / 1.1 / 1.2 / 1.3 / 2)

    func testFrozenCompanyPrivateCosDecodersAndEnsureContractPreserved() throws {
        // v1 uncreated, v1 preparing, v1.1 202 accepted, v1.3 capability, v2 capability
        let uncreated = try NativeAPI.decode(
            CompanyPrivateCosView.self,
            from: try privateCosFixture("v1-lazy-first-open.uncreated.response.json")
        )
        XCTAssertEqual(uncreated.state, "uncreated")
        XCTAssertNil(uncreated.binding)

        let preparing = try NativeAPI.decode(
            CompanyPrivateCosView.self,
            from: try privateCosFixture("v1-lazy-first-open.preparing.response.json")
        )
        XCTAssertEqual(preparing.state, "preparing")
        XCTAssertNotNil(preparing.binding)

        let accepted = try NativeAPI.decode(
            CompanyPrivateCosView.self,
            from: try privateCosFixture("v1.1-ensure-accepted.response.json")
        )
        XCTAssertEqual(accepted.state, "preparing")
        XCTAssertNil(accepted.binding)

        XCTAssertThrowsError(try NativeAPI.decode(
            CompanyPrivateCosView.self,
            from: try privateCosFixture("v1.1-ensure-unversioned.response.json")
        ))

        let cap13 = try NativeAPI.decode(
            CompanyPrivateCosCapability.self,
            from: try privateCosFixture("v1.3-capability.response.json")
        )
        XCTAssertEqual(cap13.profile, "atum.company-private-cos/1.3")
        XCTAssertEqual(cap13.displayName, "Chief of Staff")

        let cap2 = try NativeAPI.decode(
            CompanyPrivateCosCapability.self,
            from: try privateCosFixture("v2-capability.json")
        )
        XCTAssertEqual(cap2.profile, "atum.company-private-cos/2")
        XCTAssertNil(cap2.displayName)

        // Frozen ensure request closed payload + allowed locales
        let reqID = try NativeID("11111111-1111-4111-8111-111111111111")
        let req = CompanyPrivateCosEnsureRequest(requestId: reqID, trigger: .dmOpen, locale: "vi")
        let encoded = try JSONEncoder().encode(req)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(Set(obj.keys), ["schemaVersion", "requestId", "action", "trigger", "locale"])
        XCTAssertEqual(obj["schemaVersion"] as? Int, 1)
        XCTAssertEqual(obj["action"] as? String, "ensure")
        XCTAssertEqual(obj["trigger"] as? String, "dm_open")
        XCTAssertEqual(obj["locale"] as? String, "vi")

        // State projection preserves paused / unavailable / retry / scope-end semantics
        var state = CompanyPrivateCosState(view: preparing)
        XCTAssertEqual(CompanyPrivateCosRowProjection.status(state: state, discovery: nil), .settingUp)
        state.failed(CompanyAPIError.refused(.denied, reason: "budget_exhausted", retryAfter: nil))
        XCTAssertEqual(CompanyPrivateCosRowProjection.status(state: state, discovery: nil), .paused)
        XCTAssertTrue(CompanyPrivateCosRowProjection.status(state: state, discovery: nil).offersRetry)
        state.failed(CompanyAPIError.unavailable)
        XCTAssertEqual(CompanyPrivateCosRowProjection.status(state: state, discovery: nil), .notAvailable)
        XCTAssertTrue(CompanyPrivateCosRowProjection.status(state: state, discovery: nil).offersRetry)
        XCTAssertTrue(CompanyPrivateCosRowProjection.endsScope(CompanyAPIError.refused(.denied, reason: nil, retryAfter: nil)))
    }

    // MARK: - 2. Frozen 1.8 schemaVersion 9 Collection Pagination (Zero DM Injection)

    /// Minimal strict verifier mirroring Platform's `companyCollectionPage18` (`schemaVersion: 9`,
    /// `collection`, `items`, `nextCursor`) to assert frozen pagination shape & zero DM injection.
    private struct FrozenCollectionPage18: Decodable, Equatable {
        let schemaVersion: Int
        let collection: String
        let items: [CompanyChannelEntry]
        let nextCursor: String?

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["schemaVersion", "collection", "items", "nextCursor"])
            let version = try c.integer("schemaVersion", minimum: 1)
            guard version == 9 else { throw ContractViolation.invalidValue }
            schemaVersion = Int(version)
            collection = try c.string("collection", minimum: 1, maximum: 64)
            items = try c.value("items")
            nextCursor = try c.nullable("nextCursor", as: String.self)
        }
    }

    func testSchemaVersion9CollectionPaginationPreservesOrderingCursorsAndZeroDmInjection() throws {
        let channelItem1: [String: Any] = [
            "schemaVersion": 2,
            "channel": [
                "id": Self.defaultChannelID,
                "companyId": Self.companyID,
                "displayName": "general",
                "visibility": "company",
                "state": "active",
                "projectId": NSNull(),
                "authorityGeneration": 1,
                "channelGeneration": 1,
                "systemKey": "default",
            ],
            "memberCount": 3,
            "room": ["state": "ready", "roomId": Self.channelRoomID],
        ]
        let channelItem2: [String: Any] = [
            "schemaVersion": 2,
            "channel": [
                "id": "a7000000-0000-4000-8000-000000000002",
                "companyId": Self.companyID,
                "displayName": "random",
                "visibility": "company",
                "state": "active",
                "projectId": NSNull(),
                "authorityGeneration": 1,
                "channelGeneration": 1,
            ],
            "memberCount": 3,
            "room": ["state": "ready", "roomId": "!channel-random:atum.example"],
        ]
        let cursor1 = "eyJ2IjoxLCJjb2xsZWN0aW9uIjoiY2hhbm5lbHMiLCJyYW5rIjowfQ"
        let page1JSON = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 9,
            "collection": "channels",
            "items": [channelItem1, channelItem2],
            "nextCursor": cursor1,
        ] as [String: Any])
        let page1 = try NativeAPI.decode(FrozenCollectionPage18.self, from: page1JSON)
        XCTAssertEqual(page1.schemaVersion, 9)
        XCTAssertEqual(page1.collection, "channels")
        XCTAssertEqual(page1.items.map(\.channel.displayName), ["general", "random"])
        XCTAssertEqual(page1.nextCursor, cursor1)
        XCTAssertFalse(page1.items.compactMap(\.room.roomId).contains(Self.ownerDmRoomID),
                       "Owner private CoS DM must NEVER be injected into 1.8 channel pagination")

        // Terminal page has null nextCursor and rejects unknown keys or wrong schemaVersion
        let terminalJSON = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 9,
            "collection": "channels",
            "items": [],
            "nextCursor": NSNull(),
        ] as [String: Any])
        let terminal = try NativeAPI.decode(FrozenCollectionPage18.self, from: terminalJSON)
        XCTAssertNil(terminal.nextCursor)
        XCTAssertTrue(terminal.items.isEmpty)

        // Rejects extra keys (e.g. an injected dmRoomId) and rejects wrong schemaVersion
        let injectedJSON = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 9,
            "collection": "channels",
            "items": [channelItem1],
            "nextCursor": NSNull(),
            "dmRoomId": Self.ownerDmRoomID,
        ] as [String: Any])
        XCTAssertThrowsError(try NativeAPI.decode(FrozenCollectionPage18.self, from: injectedJSON))

        // Channel directory + room directory never inject the owner DM room
        let directoryJSON = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 2,
            "channels": [channelItem1, channelItem2],
        ] as [String: Any])
        let directory = try XCTUnwrap(try CompanyWorkspaceWire.decodeChannelDirectory(directoryJSON).value)
        var roomDirectory = CompanyRoomDirectory()
        roomDirectory.absorb(directory, companyID: try NativeID(Self.companyID))
        XCTAssertTrue(roomDirectory.isCompanyChannel(Self.channelRoomID))
        XCTAssertFalse(roomDirectory.isCompanyChannel(Self.ownerDmRoomID))
    }

    // MARK: - 3. Simultaneous Shared-Identity Test (Channel + Owner DM + Roster + Restore + Turn Lease)

    func testSimultaneousSharedIdentityChannelOwnerDmNotificationsRestoreRosterAndTurnLease() throws {
        // One shared company bot identity (`sharedAgentPrincipal`, `sharedBotUserID`) serves
        // BOTH the company channel (`channelRoomID`) AND the owner's private CoS DM (`ownerDmRoomID`).
        let channelDirectoryJSON = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 2,
            "channels": [[
                "schemaVersion": 2,
                "channel": [
                    "id": Self.defaultChannelID,
                    "companyId": Self.companyID,
                    "displayName": "general",
                    "visibility": "company",
                    "state": "active",
                    "projectId": NSNull(),
                    "authorityGeneration": 1,
                    "channelGeneration": 1,
                    "systemKey": "default",
                ],
                "memberCount": 4,
                "room": ["state": "ready", "roomId": Self.channelRoomID],
            ]],
        ] as [String: Any])
        let directory = try XCTUnwrap(try CompanyWorkspaceWire.decodeChannelDirectory(channelDirectoryJSON).value)
        var roomDirectory = CompanyRoomDirectory()
        roomDirectory.absorb(directory, companyID: try NativeID(Self.companyID))

        let privateCosJSON = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 1,
            "state": "ready",
            "pair": [
                "companyPrincipal": Self.companyID,
                "memberPrincipal": Self.ownerPrincipal,
                "membershipIncarnation": Self.incarnation1,
            ],
            "greetingState": "published",
            "binding": [
                "scope": [
                    "pair": [
                        "companyPrincipal": Self.companyID,
                        "memberPrincipal": Self.ownerPrincipal,
                        "membershipIncarnation": Self.incarnation1,
                    ],
                    "authorityEpoch": 1,
                    "contextEpoch": 1,
                    "homeGeneration": 1,
                ],
                "agentPrincipal": Self.sharedAgentPrincipal,
                "agentUserId": Self.sharedBotUserID,
                "executorId": Self.sharedExecutorID,
                "homeId": Self.sharedHomeID,
                "roomId": Self.ownerDmRoomID,
                "storeGeneration": 1,
                "profileDigest": Self.digest64,
            ],
        ] as [String: Any])
        let readyView = try NativeAPI.decode(CompanyPrivateCosView.self, from: privateCosJSON)
        let binding = try XCTUnwrap(readyView.binding)

        var bindings = CompanyPrivateCosBindings()
        bindings.beginAccount("account-owner")
        bindings.apply(readyView, companyID: Self.companyID, accountID: "account-owner")

        // A. Disjoint room classification: channel vs owner DM vs personal
        XCTAssertTrue(roomDirectory.isCompanyChannel(Self.channelRoomID))
        XCTAssertNil(bindings.companyID(owning: Self.channelRoomID))

        XCTAssertEqual(bindings.companyID(owning: Self.ownerDmRoomID), Self.companyID)
        XCTAssertFalse(roomDirectory.isCompanyChannel(Self.ownerDmRoomID))

        XCTAssertFalse(roomDirectory.isCompanyChannel(Self.personalRoomID))
        XCTAssertNil(bindings.companyID(owning: Self.personalRoomID))

        // B. LiveRosterRows filtering invariants: bound private DM room, shared bot MXID & principal
        // are all excluded from personal Home rows, while personal rooms stay visible.
        XCTAssertTrue(bindings.roomIDs.contains(Self.ownerDmRoomID))
        XCTAssertTrue(bindings.agentUserIDs.contains(Self.sharedBotUserID))
        XCTAssertTrue(bindings.agentPrincipals.contains(Self.sharedAgentPrincipal))
        XCTAssertFalse(bindings.roomIDs.contains(Self.personalRoomID))

        // C. Named Company Bot identity decorates channel mentions with canonical name/handle
        let namedBot = CompanyBotIdentity(
            source: .profile,
            displayName: "Evelyn",
            displayHandle: "@evelyn_bot",
            pendingHandle: nil,
            avatarMxc: nil,
            agentUserID: Self.sharedBotUserID,
            agentState: .ready,
            isNamed: true
        )
        let decorated = namedBot.decorate([
            MentionCandidate(userID: Self.sharedBotUserID, name: "Chief of Staff", handle: nil),
            MentionCandidate(userID: Self.ownerUserID, name: "Owner", handle: "owner"),
        ])
        XCTAssertEqual(decorated[0].name, "Evelyn")
        XCTAssertEqual(decorated[0].handle, "evelyn_bot")
        XCTAssertEqual(decorated[1].name, "Owner")

        // D. Turn-presentation binding isolation between channel & owner DM on the SAME shared bot!
        let channelBinding = CompanyTurnBinding(
            companyID: Self.companyID,
            agentPrincipal: Self.sharedAgentPrincipal,
            agentUserID: Self.sharedBotUserID,
            roomID: Self.channelRoomID,
            audience: .channel(id: Self.defaultChannelID)
        )
        let dmBinding = CompanyTurnBinding(
            companyID: Self.companyID,
            agentPrincipal: binding.agentPrincipal.rawValue,
            agentUserID: binding.agentUserId,
            roomID: binding.roomId,
            audience: .privateCos(
                memberPrincipal: binding.scope.pair.memberPrincipal.rawValue,
                membershipIncarnation: binding.scope.pair.membershipIncarnation.rawValue
            )
        )
        XCTAssertNotEqual(channelBinding, dmBinding)
        XCTAssertEqual(channelBinding.agentUserID, dmBinding.agentUserID)
        XCTAssertEqual(channelBinding.agentPrincipal, dmBinding.agentPrincipal)

        // Verify turn-presentation lease admission precondition: ready, unencrypted, exact 2 joined [self, boundBot]
        func admitsPrivateCosLease(view: CompanyPrivateCosView, roomID: String,
                                   isEncrypted: Bool, joinedMembers: Set<String>, ownUserID: String) -> Bool {
            guard view.state == "ready", let b = view.binding, b.roomId == roomID,
                  !isEncrypted, ownUserID != b.agentUserId,
                  joinedMembers == [ownUserID, b.agentUserId] else { return false }
            return true
        }
        XCTAssertTrue(admitsPrivateCosLease(
            view: readyView, roomID: Self.ownerDmRoomID, isEncrypted: false,
            joinedMembers: [Self.ownerUserID, Self.sharedBotUserID], ownUserID: Self.ownerUserID
        ))
        // Rejects encrypted room
        XCTAssertFalse(admitsPrivateCosLease(
            view: readyView, roomID: Self.ownerDmRoomID, isEncrypted: true,
            joinedMembers: [Self.ownerUserID, Self.sharedBotUserID], ownUserID: Self.ownerUserID
        ))
        // Rejects third participant in DM room
        XCTAssertFalse(admitsPrivateCosLease(
            view: readyView, roomID: Self.ownerDmRoomID, isEncrypted: false,
            joinedMembers: [Self.ownerUserID, Self.sharedBotUserID, "@teammate:atum.example"],
            ownUserID: Self.ownerUserID
        ))
        // Rejects channel room ID against DM binding
        XCTAssertFalse(admitsPrivateCosLease(
            view: readyView, roomID: Self.channelRoomID, isEncrypted: false,
            joinedMembers: [Self.ownerUserID, Self.sharedBotUserID], ownUserID: Self.ownerUserID
        ))

        // E. RoomContext isolates channel scope from privateCos scope
        var channelContext = RoomContext(kind: .group, ownUserID: Self.ownerUserID)
        channelContext.companyTurnScope = .channel(threadRoot: "$root1", binding: channelBinding)
        var dmContext = RoomContext(kind: .person, ownUserID: Self.ownerUserID)
        dmContext.isCompanyPrivateCos = true
        dmContext.companyTurnScope = .privateCos(binding: dmBinding)
        XCTAssertEqual(channelContext.activeCompanyBinding, channelBinding)
        XCTAssertEqual(dmContext.activeCompanyBinding, dmBinding)
        XCTAssertFalse(channelContext.isCompanyPrivateCos)
        XCTAssertTrue(dmContext.isCompanyPrivateCos)

        // F. Incarnation replacement or account switch clears prior binding cleanly
        bindings.beginAccount("account-other")
        XCTAssertTrue(bindings.roomIDs.isEmpty)
        XCTAssertTrue(bindings.agentUserIDs.isEmpty)
        XCTAssertTrue(bindings.agentPrincipals.isEmpty)
    }

    // MARK: - 4. Frozen v1.0.12 Capability & Wire Contracts Untouched

    func testFrozenCapabilitiesHeaderAndCompanyWiresRemainIntact() {
        XCTAssertEqual(MobileWorkContract.capabilitiesHeader, "x-atum-capabilities")
        XCTAssertEqual(MobileWorkContract.capabilitiesHeaderValue, "1")
        XCTAssertEqual(CompanyWire.headerName, "Atum-Company-Wire")
        XCTAssertEqual(CompanyWire.v1_1.rawValue, "1.1")
        XCTAssertEqual(CompanyWire.v1_3.rawValue, "1.3")
        XCTAssertEqual(CompanyWire.v1_8.rawValue, "1.8")
    }
}
