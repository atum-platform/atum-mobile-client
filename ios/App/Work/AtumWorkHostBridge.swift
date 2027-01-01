import AtumNativeAPI
import Foundation
import UIKit
#if canImport(AtumWorkMobile)
import AtumWorkMobile
import WebKit
#endif

// REQ-T3-MOBILE-LITERAL-GRAFT-01 P1-D2: the app end of the native T3 graft.
//
// `AtumWorkMobile` is the framework `expo-brownfield` generates from the Work
// mobile app (`AtumWorkMobile-release`, built on the release Mac). It carries
// `ReactNativeHostManager`, `ReactNativeViewController` and
// `BrownfieldMessaging`, and imports `ExpoBrownfield` only internally, so the
// guard names the generated module rather than `ExpoBrownfield`. Until
// `ios/project.yml` links it, this file compiles to the factory alone,
// `WorkGraftNativeLink.host` is nil and the Work tab keeps
// `WorkT3WebGraftView`. Every rule lives in `AtumNativeAPI`
// (`WorkGraftController`, `WorkGraftHostBridge`, `WorkGraftLifecycle`) and is
// covered by SwiftPM tests; the code below is only the expo-brownfield seam.

/// One per process: the controller and the React Native view it hosts.
@MainActor
final class WorkGraftHost {
    let controller: WorkGraftController
    private let makeView: @MainActor ([String: Any]) -> UIViewController
    private var observers: [NSObjectProtocol] = []

    init(controller: WorkGraftController, makeView: @escaping @MainActor ([String: Any]) -> UIViewController) {
        self.controller = controller
        self.makeView = makeView
        let center = NotificationCenter.default
        let events: [(Notification.Name, @MainActor (WorkGraftController) -> Void)] = [
            (UIApplication.didBecomeActiveNotification, { $0.foreground() }),
            (UIApplication.didEnterBackgroundNotification, { $0.background() }),
            (UIApplication.protectedDataDidBecomeAvailableNotification, { $0.protectedDataAvailable() }),
        ]
        for (name, action) in events {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak controller] _ in
                MainActor.assumeIsolated {
                    if let controller { action(controller) }
                }
            })
        }
        // A cleanup a previous process could not finish resumes at launch.
        controller.retry(.launch)
    }

    /// The React Native root for the mounted generation. Only called while the
    /// controller reports `.mounted`, after the lifecycle initialised the host.
    func makeViewController(initialProps: [String: Any]) -> UIViewController { makeView(initialProps) }
}

@MainActor
enum WorkGraftNativeLink {
    /// The process's graft host, or nil when the generated runtime is not linked.
    static let host: WorkGraftHost? = makeHost()

    private static func makeHost() -> WorkGraftHost? {
        #if canImport(AtumWorkMobile)
        return BrownfieldWorkGraft.makeHost()
        #else
        return nil
        #endif
    }
}

#if canImport(AtumWorkMobile)
@MainActor
private enum BrownfieldWorkGraft {
    static func makeHost() -> WorkGraftHost? {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let runtime = BrownfieldWorkRuntime()
        let controller = WorkGraftController(
            runtime: runtime,
            // Outside every graft wipe path (plan §3.4): only the marker and fence live here.
            store: WorkGraftFileMarkerStore(directory: support.appendingPathComponent("com.atum.work-graft-host",
                                                                                    isDirectory: true)),
            storage: WorkGraftSystemStorage(cookieStores: [WorkGraftSharedHTTPCookies(), WorkGraftWebKitCookies()]),
            manifestData: {
                // The bundle's own storage inventory (P1-B). Missing means the
                // wipe set is unknown: the lifecycle locks Work, failing closed.
                let bundle = Bundle(for: ReactNativeHostManager.self)
                guard let url = bundle.url(forResource: "storageManifest", withExtension: "json") else {
                    throw CocoaError(.fileNoSuchFile)
                }
                return try Data(contentsOf: url)
            })
        let transport = BrownfieldWorkTransport(bridge: controller.bridge)
        controller.bridge.connect(transport)
        runtime.transport = transport
        return WorkGraftHost(controller: controller) { props in runtime.makeViewController(initialProps: props) }
    }
}

/// `ReactNativeHostManager`: `initialize()` on the first mount,
/// `initializeInstance()` on every later one, `cleanupPreviousInstance()` at
/// teardown. The view controller is created only after one of the first two.
@MainActor
private final class BrownfieldWorkRuntime: WorkGraftRuntime {
    var transport: BrownfieldWorkTransport?
    private var viewController: UIViewController?

    func initialize() {
        ReactNativeHostManager.shared.initialize()
        transport?.listen()
    }

    func initializeInstance() {
        ReactNativeHostManager.shared.initializeInstance()
        transport?.listen()
    }

    func makeViewController(initialProps: [String: Any]) -> UIViewController {
        if let viewController { return viewController }
        let created = ReactNativeViewController(moduleName: "main", initialProps: initialProps)
        viewController = created
        return created
    }

    func detachViewController() throws {
        guard let viewController else { return }
        viewController.willMove(toParent: nil)
        viewController.view.removeFromSuperview()
        viewController.removeFromParent()
        self.viewController = nil
    }

    func cleanupPreviousInstance() throws {
        ReactNativeHostManager.shared.cleanupPreviousInstance()
    }
}

/// `BrownfieldMessaging` both ways. JS messages may arrive off the main
/// thread; each is handed to the host bridge on the main actor.
@MainActor
private final class BrownfieldWorkTransport: WorkGraftMessageTransport {
    private weak var bridge: WorkGraftHostBridge?
    private var listener: String?

    init(bridge: WorkGraftHostBridge) { self.bridge = bridge }

    func listen() {
        guard listener == nil else { return }
        // Expo 58 iterates its listeners on the JS thread without locking.
        // Install once before loading JS. The process bridge fences generations.
        listener = BrownfieldMessaging.addListener { @Sendable [weak bridge] message in
            nonisolated(unsafe) let message = message
            DispatchQueue.main.async {
                MainActor.assumeIsolated { bridge?.receive(message) }
            }
        }
    }

    func send(_ message: WorkGraftMessage) {
        BrownfieldMessaging.sendMessage(message.mapValues { Optional($0) })
    }
}

/// The default WebKit store, for any web content the graft opens. Only the
/// tunnel host's own cookies go; the store is never cleared wholesale.
@MainActor
private final class WorkGraftWebKitCookies: WorkGraftCookieStore {
    private var store: WKHTTPCookieStore { WKWebsiteDataStore.default().httpCookieStore }

    func removeCookies(forHost host: String) async throws {
        for cookie in await store.allCookies()
        where WorkGraftSystemStorage.cookie(domain: cookie.domain, matchesHost: host) {
            await store.deleteCookie(cookie)
        }
    }

    func hasCookies(forHost host: String) async throws -> Bool {
        await store.allCookies().contains { WorkGraftSystemStorage.cookie(domain: $0.domain, matchesHost: host) }
    }
}
#endif
