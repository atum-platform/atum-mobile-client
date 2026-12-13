#if DEBUG
import AtumChat
import AtumNativeAPI
import Foundation

/// Debug only: `-AtumScriptedAppPanel <pages|empty|failed|connect>` gives a
/// scripted app chat's side panel (AS-11) a synthetic Moon catalog entry and
/// manifest, decoded by the real wire types and run through the real
/// `AppPanelPagesPolicy`. The route names and glyphs are desktop's playground
/// fixture (`matrix/playground/app-look-fixtures.ts`). A page's launch is
/// recorded for the UI probe and answers "could not open": no network, no
/// Safari. The same manifest places Readings and Match in the composer (and
/// Top up, which the phone keeps off), so a scripted Moon chat's `+` lists
/// the app's actions through the real `AppComposerActionsPolicy`.
@MainActor
enum ScriptedAppPanel {
    enum Mode: String {
        case pages, empty, failed, connect
    }

    static func mode(arguments: [String] = ProcessInfo.processInfo.arguments) -> Mode? {
        guard let index = arguments.firstIndex(of: AtumLaunchArguments.scriptedAppPanelFlag) else { return nil }
        guard index + 1 < arguments.count else { return .pages }
        return Mode(rawValue: arguments[index + 1]) ?? .pages
    }

    static func actions(isAppChat: Bool,
                        arguments: [String] = ProcessInfo.processInfo.arguments) -> AppPanelActions? {
        guard isAppChat, let mode = mode(arguments: arguments) else { return nil }
        let app = descriptor(linked: mode != .connect)
        let manifest: AppWorkspaceSnapshot? = switch mode {
        case .pages, .connect: Self.workspace(pages: true)
        case .empty: Self.workspace(pages: false)
        case .failed: nil
        }
        // With `-AtumScriptedAppManage`, the pages close as the live model's do
        // while a Disconnect or Withdraw has left the phone (slice 1).
        let closed: @MainActor () -> Bool = {
            manageMode(arguments: arguments) != nil && manageMemory.isWithdrawalPending(manageBinding)
        }
        return AppPanelActions(
            current: { failed in
                let state = AppPanelPagesPolicy.state(app: app, workspace: manifest, readFailed: failed)
                return closed() ? AppManagePolicy.closingPages(state) : state
            },
            refresh: {
                UITestProbe.append("refresh", to: "app-panel.txt")
                return manifest != nil
            },
            launch: { routeID in
                UITestProbe.append("launch \(routeID)", to: "app-panel.txt")
                guard manageMode(arguments: arguments) == .heldGate else {
                    try? await Task.sleep(for: .milliseconds(400))
                    return nil
                }
                // The mint is held until the Withdraw has left the phone, then released.
                heldGate.launchBegan = true
                UITestProbe.append("launch began", to: "app-manage.txt")
                // Bounded past the Withdraw's own wait, so the mint never
                // outlasts a request that has not yet left.
                for _ in 0..<400 where !closed() { try? await Task.sleep(for: .milliseconds(100)) }
                try? await Task.sleep(for: .milliseconds(300))
                UITestProbe.append("mint released", to: "app-manage.txt")
                return nil
            },
            authority: {
                guard !closed() else { return nil }
                return AppContentContainerAuthority(
                    accountKey: "scripted-account",
                    accountGeneration: 1,
                    appID: app.appID.rawValue,
                    bindingKey: app.appVersionID.rawValue + "|" + app.link.state.rawValue
                )
            },
            withdrawn: closed
        )
    }

    /// The scripted Moon chat's `+` menu: empty without the flag, so every
    /// other scripted app chat keeps its composer as it was.
    static func composerActions(locale: String,
                                arguments: [String] = ProcessInfo.processInfo.arguments) -> [AppBotComposerAction] {
        guard let mode = mode(arguments: arguments) else { return [] }
        let app = descriptor(linked: mode != .connect)
        let manifest: AppWorkspaceSnapshot? = switch mode {
        case .pages, .connect: Self.workspace(pages: true)
        case .empty: Self.workspace(pages: false)
        case .failed: nil
        }
        return AppComposerActionsPolicy.actions(app: app, workspace: manifest).map {
            AppBotComposerAction(routeID: $0.id, routeLabel: $0.label, locale: locale, icon: $0.icon)
        }
    }

    // MARK: Account and Settings (account-settings plan slice 1)

    enum ManageMode: String {
        /// Linked and allowed; Disconnect and Withdraw are confirmed.
        case linked
        /// Linked and allowed; both answers are lost after they left the phone,
        /// and the fresh reads still show the old state.
        case unknown
        /// Every read fails: "Can't check right now", no action.
        case cantCheck
        /// A Bot API app never linked through Atum; Withdraw is not offered.
        case botapi
        /// As `linked`, but a Withdraw waits at its dispatch check (authorization
        /// suspended) until a page launch has begun and XCTest has seen the page
        /// sheet (`release-withdraw` in the probe folder), and that launch's mint
        /// is held until the request has left (review R1 P1-5).
        case heldGate
    }

    static func manageMode(arguments: [String] = ProcessInfo.processInfo.arguments) -> ManageMode? {
        guard let index = arguments.firstIndex(of: AtumLaunchArguments.scriptedAppManageFlag) else { return nil }
        guard index + 1 < arguments.count else { return .linked }
        return ManageMode(rawValue: arguments[index + 1]) ?? .linked
    }

    /// One scripted account's link and permission, changed by the scripted answers.
    @MainActor
    private final class ManageWorld {
        var linked = true
        var consent = "accepted"
    }

    private static let manageMemory = AppManageMemory()
    private static let manageBinding = AppManageBinding(
        accountGeneration: 1, accountKey: "scripted-account", appID: ScriptedCast.moonAppID,
        appVersionID: version, roomID: "!scripted-app")

    @MainActor
    private final class HeldGate {
        var launchBegan = false
        /// XCTest writes this once it has seen the page sheet, as B13 releases
        /// Moon's answer. Without a probe folder only the launch is awaited.
        let release = UITestProbe.folder?.appendingPathComponent("release-withdraw")

        var released: Bool {
            launchBegan && release.map { FileManager.default.fileExists(atPath: $0.path) } != false
        }
    }

    private static let heldGate = HeldGate()

    static func manageActions(isAppChat: Bool,
                              arguments: [String] = ProcessInfo.processInfo.arguments) -> AppManagePort? {
        guard isAppChat, let mode = manageMode(arguments: arguments) else { return nil }
        let app = descriptor(linked: mode != .botapi, botAPI: mode == .botapi)
        let world = ManageWorld()
        world.linked = mode != .botapi
        let binding = manageBinding
        func log(_ line: String) { UITestProbe.append(line, to: "app-manage.txt") }
        func connection() -> AppConnectionSnapshot.Connection {
            let body = world.linked
                ? #"{"state":"linked","connectionRequired":true,"available":true,"readiness":"ready"}"#
                : mode == .botapi
                    ? #"{"state":"never_linked","connectionRequired":true,"available":true,"readiness":"not_linked"}"#
                    : #"{"state":"unlinked","connectionRequired":true,"cleanup":"complete","available":true,"readiness":"not_linked"}"#
            return decode(AppConnectionSnapshot.Connection.self, json(body))
        }
        func status() -> AppBotSetupStatus {
            let consent = world.consent == "accepted"
                ? #"{"state":"accepted","disclosure_version":3,"locale":"vi","accepted_at":"2026-12-01T00:00:00.000Z"}"#
                : #"{"state":"\#(world.consent)","disclosure_version":3,"locale":null,"accepted_at":null}"#
            let link = world.linked ? #"{"state":"linked","ready":true,"available":true}"#
                : #"{"state":"\#(mode == .botapi ? "never_linked" : "unlinked")","ready":false,"available":false}"#
            return decode(AppBotSetupStatus.self,
                          json(#"{"profile":"atum.app-bot-status/1","bot":null,"consent":\#(consent),"link":\#(link),"room_id":null}"#))
        }
        return AppManagePort(
            facts: { AppManageFacts(app: app) },
            binding: { binding },
            activeRoomID: { binding.roomID },
            readConnection: {
                log("read connection")
                try? await Task.sleep(for: .milliseconds(150))
                return mode == .cantCheck ? nil : connection()
            },
            readStatus: {
                log("read status")
                try? await Task.sleep(for: .milliseconds(150))
                return mode == .cantCheck ? nil : status()
            },
            disconnect: { gate in
                guard gate() else { return .failed }
                log("disconnect")
                try? await Task.sleep(for: .milliseconds(300))
                guard mode != .unknown else { return .failed }
                world.linked = false
                return .answered(AppDisconnectAnswer(state: .unlinked, proxyCleanup: .complete))
            },
            withdraw: { gate in
                if mode == .heldGate {
                    // Leaving closes the page sheet at once, so the request waits
                    // until XCTest has seen it (bounded: it never hangs).
                    for _ in 0..<300 where !heldGate.released { try? await Task.sleep(for: .milliseconds(100)) }
                }
                guard gate() else { return .failed }
                log("withdraw")
                try? await Task.sleep(for: .milliseconds(300))
                guard mode != .unknown else { return .failed }
                world.consent = "revoked"
                return .answered(status())
            },
            closeLocalAuthority: { _ in log("close pages") },
            refreshCatalog: {
                log("catalog")
                return mode != .cantCheck
            },
            memory: manageMemory
        )
    }

    private static func json(_ text: String) -> Any {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) ?? [:]
    }

    private static func descriptor(linked: Bool, botAPI: Bool = false) -> AppDescriptor {
        let icon: [String: Any] = ["url": "https://scripted.atum.test/moon.png",
                                   "sha256": String(repeating: "a", count: 64)]
        let entry: [String: Any] = [
            "app": "moon",
            "app_id": ScriptedCast.moonAppID,
            "app_version_id": version,
            "name": ["vi": "Moon", "en": "Moon"],
            "subtitle": ["vi": "Lắng nghe và cùng bạn nhìn lại hôm nay.",
                         "en": "Listens, and looks back on today with you."],
            "description": NSNull(),
            "icon": icon,
            "accent": "#2c8078",
            "affiliation": "first_party",
            "verified": true,
            "verification": "official",
            "availability": "available",
            "roster_default": true,
            "roster_order": 0,
            "supported_modes": ["direct"],
            "matrix_room_context": "addressed_only",
            "has_surface": true,
            "link": ["mode": "external_account", "state": linked ? "linked" : (botAPI ? "never_linked" : "unlinked")],
            "bot": [
                "v": 1,
                "user_id": "@app-moon:atumplatform.com",
                "handle": "moon_bot",
                "display_name": "Moon",
                "avatar": icon,
                "device_generation": 1,
                "device": ["device_id": "MOON.1",
                           "ed25519": String(repeating: "A", count: 43),
                           "curve25519": String(repeating: "B", count: 43)],
                "state": "active",
                "groups": true,
                "consent": "accepted",
                "disclosure_version": 3,
                "open_route_id": "chat",
                "open_shared_memory": false,
                "purchase_route_id": "top-up",
                "transport_mode": botAPI ? "bot_api" : "legacy_turn",
            ] as [String: Any],
        ]
        return decode(AppCatalogResponse.self, ["profile": AppCatalogResponse.profile, "apps": [entry]]).apps[0]
    }

    private static let version = "00000000-0000-4000-8000-00000000b0a1"

    private static func workspace(pages: Bool) -> AppWorkspaceSnapshot {
        func route(_ id: String, _ en: String, _ vi: String, _ icon: String,
                   placements: [String] = ["menu"]) -> [String: Any] {
            ["id": id, "label": ["vi": vi, "en": en], "icon": icon, "path": "/" + id,
             "placements": placements, "session": "required"]
        }
        let routes = [route("chat", "Chat", "Trò chuyện", "message")] + (pages ? [
            route("library", "Library", "Thư viện", "books"),
            route("readings", "Readings", "Luận Giải", "book-2", placements: ["menu", "composer"]),
            route("match", "Match", "Nhân Duyên", "hearts", placements: ["menu", "composer"]),
            route("tarot", "Tarot", "Tarot", "cards"),
            route("top-up", "Top up", "Nạp tin nhắn", "coin", placements: ["composer"]),
        ] : [])
        var object: [String: Any] = [
            "profile": "atum.app-workspace/1",
            "descriptor": ["app": "moon", "app_version_id": version],
            "manifest": [
                "profile": "atum.remote-app-manifest/1",
                "app": ["slug": "moon", "app_version_id": version],
                "launch": ["profile": "atum.app-launch/1", "path": "/atum/launch"],
                "routes": routes,
            ] as [String: Any],
            "web_origin": "https://moon.atumplatform.com",
            "network_origins": [Any](),
        ]
        if pages {
            object["app_panel"] = [
                "profile": AppPanelContract.profile,
                "pages": [
                    ["route_id": "readings", "glyph": "book-open-text"],
                    ["route_id": "library", "glyph": "books"],
                    ["route_id": "match", "glyph": "heart"],
                    ["route_id": "tarot", "glyph": "cards"],
                ],
            ] as [String: Any]
        }
        let workspace = decode(AppWorkspaceSnapshot.self, object)
        // As `AppWorkspaceReads` does for a live read (REL-B4 fix round r19):
        // Moon's `/top-up` is then held wherever its link is pasted.
        workspace.recordCommerceOrigin(purchaseRouteID: "top-up")
        return workspace
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ object: Any) -> T {
        do {
            return try NativeAPI.decode(type, from: JSONSerialization.data(withJSONObject: object))
        } catch {
            preconditionFailure("scripted app panel: \(T.self) does not decode: \(error)")
        }
    }
}
#endif
