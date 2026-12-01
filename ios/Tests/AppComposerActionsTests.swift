import Foundation
import XCTest
@testable import AtumNativeAPI

/// An app chat's `+` menu (desktop `matrix/app-bots/use-composer-actions.ts`,
/// `electron/matrix/app-workspace.ts` `menu().actions`).
final class AppComposerActionsTests: XCTestCase {
    private let version = "00000000-0000-4000-8000-088a99dcb870"

    private func route(_ id: String, _ en: String, icon: String = "book",
                       placements: String = #"["composer"]"#, session: String = "required") -> String {
        #"{"id":"\#(id)","label":{"vi":"vi-\#(en)","en":"\#(en)"},"icon":"\#(icon)","path":"/\#(id)","placements":\#(placements),"session":"\#(session)"}"#
    }

    private func workspace(slug: String = "moon", routes: [String],
                           launch: String = #"{"profile":"atum.app-launch/1","path":"/atum/launch"}"#,
                           version: String? = nil) throws -> AppWorkspaceSnapshot {
        let v = version ?? self.version
        let data = Data("""
        {"profile":"atum.app-workspace/1","descriptor":{"app":"\(slug)","app_version_id":"\(v)"},
         "manifest":{"profile":"atum.remote-app-manifest/1","app":{"slug":"\(slug)","app_version_id":"\(v)"},
          "launch":\(launch),"routes":[\(routes.joined(separator: ","))]},
         "web_origin":"https://\(slug).atumplatform.com","network_origins":[]}
        """.utf8)
        return try NativeAPI.decode(AppWorkspaceSnapshot.self, from: data)
    }

    private func app(slug: String = "moon", link: String = "linked", mode: String = "external_account",
                     availability: String = "available", state: String = "active",
                     consent: String = "accepted", transport: String? = nil) throws -> AppDescriptor {
        let device = state == "active"
            ? #"{"device_id":"BOT.1","ed25519":"\#(String(repeating: "A", count: 43))","curve25519":"\#(String(repeating: "B", count: 43))"}"#
            : "null"
        let transportField = transport.map { #","transport_mode":"\#($0)""# } ?? ""
        let data = Data("""
        {"profile":"\(AppCatalogResponse.profile)","apps":[{
         "app":"\(slug)","app_id":"00000000-0000-4000-8000-00000000a001","app_version_id":"\(version)",
         "name":{"vi":"App","en":"App"},"subtitle":null,
         "description":null,"icon":null,"accent":null,"affiliation":"first_party",
         "verified":true,"verification":"official","availability":"\(availability)","roster_default":true,
         "roster_order":0,"supported_modes":["direct"],"matrix_room_context":"addressed_only","has_surface":true,
         "link":{"mode":"\(mode)","state":"\(link)"},
         "bot":{"v":1,"user_id":"@app-\(slug):atumplatform.com","handle":"\(slug)_bot","display_name":"App",
          "avatar":{"url":"https://\(slug).atumplatform.com/a.png","sha256":"\(String(repeating: "a", count: 64))"},
          "device_generation":1,"device":\(device),"state":"\(state)","groups":true,"consent":"\(consent)",
          "disclosure_version":3,"open_route_id":"chat","open_shared_memory":false,
          "purchase_route_id":"top-up"\(transportField)}}]}
        """.utf8)
        return try NativeAPI.decode(AppCatalogResponse.self, from: data).apps[0]
    }

    /// Moon-shaped: two composer routes, a menu-only page, the chat itself
    /// placed in the composer too, and the purchase route.
    private var moonRoutes: [String] {
        [route("chat", "Chat", icon: "message", placements: #"["menu","composer"]"#),
         route("library", "Library", icon: "books", placements: #"["menu"]"#),
         route("readings", "Readings", icon: "book-2", placements: #"["menu","composer"]"#),
         route("match", "Match", icon: "hearts"),
         route("top-up", "Top up", icon: "coin")]
    }

    func testEveryComposerRouteIsListedInManifestOrderWithItsLabelAndIcon() throws {
        let actions = AppComposerActionsPolicy.actions(app: try app(), workspace: try workspace(routes: moonRoutes))
        XCTAssertEqual(actions.map(\.id), ["readings", "match"])
        XCTAssertEqual(actions.map(\.icon), ["book-2", "hearts"])
        XCTAssertEqual(actions.map { $0.label.localized(locale: "vi") }, ["vi-Readings", "vi-Match"])
        XCTAssertEqual(actions.map { $0.label.localized(locale: "en") }, ["Readings", "Match"])
    }

    /// Not only Moon, and not only Readings: any app's composer routes.
    func testAnyAppGetsItsComposerRoutes() throws {
        let andy = try app(slug: "andy")
        let routes = [route("chat", "Chat", placements: #"["menu"]"#),
                      route("tasks", "Tasks", icon: "checklist"), route("notes", "Notes", icon: "file")]
        XCTAssertEqual(AppComposerActionsPolicy.actions(app: andy, workspace: try workspace(slug: "andy", routes: routes))
            .map(\.id), ["tasks", "notes"])
    }

    /// Desktop: "The app DM is already its canonical chat."
    func testTheOpenRouteIsNeverAnAction() throws {
        let actions = AppComposerActionsPolicy.actions(
            app: try app(), workspace: try workspace(routes: [route("chat", "Chat")]))
        XCTAssertTrue(actions.isEmpty)
    }

    /// App Store 3.1.1 (REL-B4): the purchase route and every commerce page stay off the phone.
    func testCommerceRoutesAreNeverActions() throws {
        let routes = [route("top-up", "Top up"), route("pricing", "Pricing"), route("wallet", "Wallet"),
                      route("subscribe", "Subscribe"), route("readings", "Readings")]
        XCTAssertEqual(AppComposerActionsPolicy.actions(app: try app(), workspace: try workspace(routes: routes))
            .map(\.id), ["readings"])
    }

    /// Desktop lists composer routes of any session.
    func testRoutesOfEitherSessionAreListed() throws {
        let routes = [route("readings", "Readings"), route("about", "About", session: "none")]
        let actions = AppComposerActionsPolicy.actions(app: try app(), workspace: try workspace(routes: routes))
        XCTAssertEqual(actions.map(\.id), ["readings", "about"])
        XCTAssertEqual(actions.map(\.session), [.required, .none])

        let noLaunch = try workspace(routes: [route("about", "About", session: "none")], launch: "null")
        XCTAssertEqual(AppComposerActionsPolicy.actions(app: try app(), workspace: noLaunch).map(\.id), ["about"])
    }

    /// Desktop's readiness, not the phone's old setup gate: a linked app whose
    /// consent is still pending keeps its `+` (its actions lead into setup).
    func testSetupPendingKeepsTheActions() throws {
        let pending = try app(consent: "required")
        XCTAssertTrue(AppComposerActionsPolicy.isReady(pending))
        XCTAssertEqual(AppComposerActionsPolicy.actions(app: pending, workspace: try workspace(routes: moonRoutes))
            .map(\.id), ["readings", "match"])
    }

    func testNoActionsUntilTheAppIsReady() throws {
        let manifest = try workspace(routes: moonRoutes)
        for unready in [try app(availability: "unavailable"), try app(state: "paused"),
                        try app(link: "unlinked")] {
            XCTAssertFalse(AppComposerActionsPolicy.isReady(unready))
            XCTAssertTrue(AppComposerActionsPolicy.actions(app: unready, workspace: manifest).isEmpty)
            XCTAssertFalse(AppComposerActionsPolicy.needsWorkspace(unready, workspace: nil))
        }
        // A Bot API room never needs the Atum link.
        let botAPI = try app(link: "unlinked", transport: "bot_api")
        XCTAssertEqual(AppComposerActionsPolicy.actions(app: botAPI, workspace: manifest).map(\.id),
                       ["readings", "match"])
    }

    func testAManifestForAnotherVersionOrAppCountsAsMissing() throws {
        let moon = try app()
        let stale = try workspace(routes: moonRoutes, version: "00000000-0000-4000-8000-000000000bad")
        XCTAssertTrue(AppComposerActionsPolicy.actions(app: moon, workspace: stale).isEmpty)
        XCTAssertTrue(AppComposerActionsPolicy.needsWorkspace(moon, workspace: stale))
        let other = try workspace(slug: "andy", routes: [route("tasks", "Tasks")])
        XCTAssertTrue(AppComposerActionsPolicy.actions(app: moon, workspace: other).isEmpty)
    }

    /// A failed read is retried at desktop's 3 s, 10 s and 30 s; a held manifest is not read again.
    func testAMissingManifestIsReadAndRetriedLikeDesktop() throws {
        let moon = try app()
        XCTAssertTrue(AppComposerActionsPolicy.needsWorkspace(moon, workspace: nil))
        XCTAssertFalse(AppComposerActionsPolicy.needsWorkspace(moon, workspace: try workspace(routes: moonRoutes)))
        XCTAssertEqual(AppComposerActionsPolicy.readRetryDelays, [.seconds(3), .seconds(10), .seconds(30)])
    }

    /// R19 fix round: the chat's read restarts when readiness, the manifest
    /// version or the account's ability to read changes, not only the room.
    func testTheReadKeyTracksReadinessVersionAndAccount() {
        let waiting = AppComposerReadKey(roomID: "!moon", slug: "moon", appVersionID: "v1",
                                         needsWorkspace: false, canRead: false)
        let ready = AppComposerReadKey(roomID: "!moon", slug: "moon", appVersionID: "v1",
                                       needsWorkspace: true, canRead: true)
        let nextVersion = AppComposerReadKey(roomID: "!moon", slug: "moon", appVersionID: "v2",
                                             needsWorkspace: true, canRead: true)
        XCTAssertFalse(waiting.startsRead)
        XCTAssertTrue(ready.startsRead)
        XCTAssertNotEqual(waiting, ready)
        XCTAssertNotEqual(ready, nextVersion)
        XCTAssertFalse(AppComposerReadKey(roomID: "!moon", slug: "moon", appVersionID: "v1",
                                          needsWorkspace: true, canRead: false).startsRead)
        XCTAssertFalse(AppComposerReadKey(roomID: "!moon", slug: "moon", appVersionID: "v1",
                                          needsWorkspace: false, canRead: true).startsRead)
    }
}
