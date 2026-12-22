import AtumChat
import XCTest
@testable import AtumNativeAPI

/// Which words an ended or paused Mac session gets. A removal is claimed only
/// when it was confirmed.
final class WorkPeerControlTests: XCTestCase {
    func testRemovedExpiredOutdatedAndUnverifiedStayApart() {
        let expected: [(WorkMobileSyncError, WorkPeerControlState?)] = [
            (.server(.targetUnknown), .accessRevoked), (.server(.bindingRevoked), .accessRevoked),
            (.server(.unauthenticated), .sessionExpired),
            (.peerUpdateRequired, .updateRequired),
            (.server(.unavailable), .temporarilyUnavailable), (.server(.signerUnavailable), .temporarilyUnavailable),
            (.transportUnavailable, .temporarilyUnavailable),
            // Never called a removal, an expiry or an outage: other copy says what these are.
            (.server(.companyHostRestricted), nil), (.server(.targetOffline), nil), (.server(.targetUnavailable), nil),
            (.server(.rateLimited), nil), (.server(.callerDenied), nil), (.server(.capabilityOff), nil),
            (.invalidResponse, nil), (.redirectRefused, nil),
        ]
        for (error, state) in expected { XCTAssertEqual(WorkPeerControlState(error), state, "\(error)") }
    }

    func testEachStateHasItsOwnLockedWords() {
        XCTAssertEqual(WorkPeerControlState.accessRevoked.title(named: true), .controlAccessRevokedTitle)
        XCTAssertEqual(WorkPeerControlState.accessRevoked.body(named: false), .controlAccessRevokedBody)
        XCTAssertNil(WorkPeerControlState.accessRevoked.action, "it is linked again on the Mac")
        XCTAssertEqual(WorkPeerControlState.sessionExpired.action, .controlReconnectAction)
        XCTAssertEqual(WorkPeerControlState.temporarilyUnavailable.action, .controlTryAgainAction)
        XCTAssertNil(WorkPeerControlState.updateRequired.action)
        XCTAssertEqual(Set(WorkPeerControlState.allCases.map(\.badge)).count, WorkPeerControlState.allCases.count)
        // With no name, no title or body asks for one.
        for state in WorkPeerControlState.allCases {
            for key in [state.badge, state.title(named: false), state.body(named: false), state.action].compactMap({ $0 }) {
                XCTAssertFalse(MultiMacCopy.text(key, locale: "en").contains("{macName}"), key.rawValue)
            }
        }
    }

    /// The app target has no local test host, so its half of the teardown is
    /// held here: one memory-only web store per session, erased as the page goes.
    func testTheWebPageKeepsNothingPastItsSession() throws {
        let ios = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(contentsOf: ios.appendingPathComponent("App/Work/WorkT3WebGraftView.swift"), encoding: .utf8)
        for needed in ["configuration.websiteDataStore = .nonPersistent()", "coordinator.teardown(webView)",
                       "ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()", "await cookieStore.deleteCookie(cookie)",
                       "sessionNonce: session.sessionNonce", "http.statusCode == 401 || http.statusCode == 403",
                       "await store.revalidateActivePeer()"] {
            XCTAssertTrue(source.contains(needed), needed)
        }
        XCTAssertFalse(source.contains("WKWebsiteDataStore.default()"))
    }
}
