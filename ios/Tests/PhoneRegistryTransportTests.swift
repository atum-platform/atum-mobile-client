import Foundation
import XCTest
@testable import AtumNativeAPI

@MainActor final class PhoneRegistryTransportTests: XCTestCase {
    override func tearDown() {
        StubURLProtocol.state.reset()
        super.tearDown()
    }

    func testTransportStatusesAndAllowlist() async throws {
        let client = NativeDomainClient(testAuthorization: { _ in "native-token" }, protocolClasses: [StubURLProtocol.self])
        for status in [201, 200, 400, 401, 403, 404, 409, 503] {
            StubURLProtocol.state.handler = { @Sendable request in
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer native-token")
                XCTAssertTrue(request.url!.path.hasPrefix("/api/matrix/v1/device-services"))
                let data = status < 300 ? Data("{}".utf8)
                    : Data("{\"error\":\"matrix_\(status)\",\"details\":{\"reason\":\"invalid\"}}".utf8)
                return .json(data, status: status)
            }
            do {
                let data = try await client.phoneDeviceServices(request: Data("{}".utf8))
                XCTAssertTrue([200, 201].contains(status))
                XCTAssertEqual(data, Data("{}".utf8))
            } catch let error as PhoneRegistryError {
                XCTAssertEqual(error.error.rawValue, "matrix_\(status)")
                XCTAssertEqual(error.details?.reason, "invalid")
            }
        }
        StubURLProtocol.state.handler = { @Sendable request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer native-token")
            XCTAssertTrue(request.url!.path.hasPrefix("/api/matrix/v1/device-services"))
            return .json("{}", status: 200)
        }
        _ = try await client.phoneDeviceServices()
        _ = try await client.phoneDeviceServices(revoking: UUID())
    }
}

/// device-service 1.3 negotiation: the list asks for phones explicitly, the
/// capability probe asks with a version no server publishes, and the pinned
/// controller keys are read from their public route.
@MainActor final class PhoneRegistryNegotiationTests: XCTestCase {
    override func tearDown() {
        StubURLProtocol.state.reset()
        super.tearDown()
    }

    private func stubAnswer(_ block: @escaping @Sendable (String?) -> (Int, Data)) {
        StubURLProtocol.state.handler = { @Sendable request in
            let (status, data) = block(request.value(forHTTPHeaderField: "Atum-Device-Service-Version"))
            return .json(data, status: status)
        }
    }

    func testListNegotiatesPhonesAndProbeReadsTheRefusal() async throws {
        let client = NativeDomainClient(testAuthorization: { _ in "native-token" }, protocolClasses: [StubURLProtocol.self])
        StubURLProtocol.state.reset()
        stubAnswer { _ in (200, Data("{\"deviceServices\":[]}".utf8)) }
        let list = try await client.listPhoneRegistrations()
        XCTAssertTrue(list.isEmpty)
        XCTAssertEqual(StubURLProtocol.state.captured.last?.value(forHTTPHeaderField: "Atum-Device-Service-Version"), "1.3")
        XCTAssertEqual(StubURLProtocol.state.captured.last?.method, "GET")

        // A 1.3 server refuses the unknown probe version: supported.
        stubAnswer { version in
            version == "0.0" ? (400, Data("{\"error\":\"matrix_400\",\"details\":{\"reason\":\"invalid\"}}".utf8))
                : (200, Data("{\"deviceServices\":[]}".utf8))
        }
        let supported = try await client.phoneRegistrySupported()
        XCTAssertTrue(supported)
        XCTAssertEqual(StubURLProtocol.state.captured.last?.value(forHTTPHeaderField: "Atum-Device-Service-Version"), "0.0")
        // An older server ignores the header and lists Macs: not supported.
        stubAnswer { _ in (200, Data("{\"deviceServices\":[]}".utf8)) }
        let legacy = try await client.phoneRegistrySupported()
        XCTAssertFalse(legacy)
        // A closed cloud gate is neither: it throws, and the caller stays closed.
        stubAnswer { _ in (503, Data("{\"error\":\"matrix_503\"}".utf8)) }
        do { _ = try await client.phoneRegistrySupported(); XCTFail("503 read as an answer") }
        catch let error as PhoneRegistryError { XCTAssertEqual(error.error, .unavailable) }
        // A proxy's HTML 502 is an outage.
        stubAnswer { _ in (502, Data("<html>".utf8)) }
        do { _ = try await client.listPhoneRegistrations(); XCTFail("502 read as an answer") }
        catch { XCTAssertEqual(error as? NativeDomainClientFailure, .transportUnavailable) }
    }

    func testRevokeAndEnrollCarryNoVersionHeaderAndControllerKeysAreRead() async throws {
        let client = NativeDomainClient(testAuthorization: { _ in "native-token" }, protocolClasses: [StubURLProtocol.self])
        StubURLProtocol.state.reset()
        stubAnswer { _ in (200, Data("{}".utf8)) }
        _ = try? await client.phoneDeviceServices(request: Data("{}".utf8))
        XCTAssertEqual(StubURLProtocol.state.captured.last?.method, "POST")
        XCTAssertNil(StubURLProtocol.state.captured.last?.value(forHTTPHeaderField: "Atum-Device-Service-Version"))
        _ = try? await client.phoneDeviceServices(revoking: UUID())
        XCTAssertEqual(StubURLProtocol.state.captured.last?.method, "DELETE")
        XCTAssertNil(StubURLProtocol.state.captured.last?.value(forHTTPHeaderField: "Atum-Device-Service-Version"))
        let active = String(repeating: "a", count: 43), retired = String(repeating: "r", count: 43)
        stubAnswer { _ in (200, Data("""
            {"keys":[{"kid":"\(active)","alg":"Ed25519","publicKey":"x","state":"active","createdAt":1},
                     {"kid":"\(retired)","alg":"Ed25519","publicKey":"x","state":"retired","createdAt":1}]}
            """.utf8)) }
        let keys = try await client.phoneControllerKeyIDs()
        XCTAssertEqual(keys, [active])
        XCTAssertEqual(StubURLProtocol.state.captured.last?.path, "/api/matrix/v1/cloud/controller-keys")
        XCTAssertNil(StubURLProtocol.state.captured.last?.value(forHTTPHeaderField: "Atum-Device-Service-Version"))
    }
}
