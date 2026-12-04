#if os(macOS)
import Foundation
import XCTest
@testable import AtumNativeAPI

@MainActor
final class ProviderDirectIntakeTests: XCTestCase {
    func testMoonLinksSubmitsToProviderAndRecoversLostResponsesFromStatus() async throws {
        let fixture = try IntakeHTTPFixture()
        defer { fixture.stop() }
        let client = fixture.client
        let apps = try await client.apps()
        let moon = try XCTUnwrap(apps.apps.first { $0.app == "moon" })
        let setup = try await client.appBotStatus(slug: moon.app)
        XCTAssertEqual(setup.consent.state, .required)

        let consent = try AppBotConsentRequest(disclosureVersion: 3, locale: .vietnamese)
        _ = try await client.acceptAppBotConsent(slug: moon.app, value: consent)
        let nonce = try AppLinkNonce(bytes: Data(repeating: 12, count: 32))
        let started = try await client.beginAppConnection(slug: moon.app, value: .init(nonce: nonce))
        let id = started.initiationID.rawValue
        let code = String(repeating: "C", count: 43)
        let returned = try XCTUnwrap(URL(string: "\(nonce.redirectURL)?code=\(code)&initiation_id=\(id)"))
        let proof = try AppLinkReturnProof.parse(returned, nonce: nonce, initiationID: started.initiationID)
        _ = try await client.confirmAppConnection(slug: moon.app, value: .init(proof: proof, disclosureVersion: 3))
        let linked = try await client.appConnection(slug: moon.app)
        XCTAssertEqual(linked.connection.readiness, .ready)
        let ready = try await client.appBotStatus(slug: moon.app)
        XCTAssertTrue(ready.link.ready)
        XCTAssertEqual(ready.consent.state, .accepted)
        let initiation = try XCTUnwrap(linked.initiation.initiationID)
        XCTAssertEqual(initiation, started.initiationID)

        let session = try await client.beginProviderIntake(app: moon, initiationID: initiation,
                                                          locale: .vietnamese, isCurrent: { true })
        let form = try requireForm(try await client.providerIntake(session, isCurrent: { true }))
        XCTAssertEqual(form.fields.map(\.name), ["preferred_name", "dob", "birth_time", "birth_city", "gender"])
        XCTAssertEqual(form.fields[0].label, "Tên gọi của bạn")
        XCTAssertEqual(form.fields.last?.options?.map(\.label), ["Nữ", "Nam"])
        XCTAssertEqual(form.invalidFields(in: ["dob": "2025-02-29", "birth_time": "24:15", "gender": "unknown"]),
                       Set(form.fields.map(\.name)))
        let forged = ProviderIntakeReceipt(binding: session.authority.binding, value: String(repeating: "R", count: 43))
        do {
            _ = try await client.completeProviderIntake(session, receipt: forged, isCurrent: { true })
            XCTFail("Completion requires a recorded provider receipt")
        } catch let NativeDomainClientFailure.http(failure) {
            XCTAssertEqual(failure.response.error, .denied)
        }

        var values = ["preferred_name": "Fixture Moon", "dob": "1990-06-02",
                      "birth_time": "08:10", "birth_city": "Fixture invalid city", "gender": "female"]
        await expectFailure(AppIntakeSubmissionFailure.invalid(field: "birth_city")) {
            try await client.submitProviderIntake(session, form: form, values: values, isCurrent: { true })
        }
        values["birth_city"] = "Mẫu Hà Nội"
        await expectFailure(NativeDomainClientFailure.transportUnavailable) {
            try await client.submitProviderIntake(session, form: form, values: values, isCurrent: { true })
        }

        let recovered = try await client.beginProviderIntake(app: moon, initiationID: initiation,
                                                            locale: .vietnamese, resuming: session, isCurrent: { true })
        let receipt = try requireReceipt(try await client.providerIntake(recovered, isCurrent: { true }))
        await expectFailure(NativeDomainClientFailure.transportUnavailable) {
            try await client.completeProviderIntake(recovered, receipt: receipt, isCurrent: { true })
        }
        let resumed = try await client.beginProviderIntake(app: moon, initiationID: initiation,
                                                          locale: .vietnamese, resuming: recovered, isCurrent: { true })
        let sameReceipt = try requireReceipt(try await client.providerIntake(resumed, isCurrent: { true }))
        let room = try await client.completeProviderIntake(resumed, receipt: sameReceipt, isCurrent: { true })
        let replay = try await client.completeProviderIntake(resumed, receipt: sameReceipt, isCurrent: { true })
        XCTAssertEqual(room.rawValue, "!intake:example.invalid")
        XCTAssertEqual(room, replay)

        let evidence = try await fixture.evidence()
        XCTAssertEqual(evidence.errors, [])
        XCTAssertEqual(evidence.moon_writes, 1)
        XCTAssertEqual(evidence.provider_backchannel, 1)
        XCTAssertEqual(evidence.completion_attempts, 3)
        XCTAssertEqual(evidence.provider_requests, ["GET moon", "POST moon", "POST moon", "GET moon", "GET moon"])
        XCTAssertFalse(evidence.requests.contains(where: { $0.hasSuffix("/bot/intake") }))
    }

    func testNovelRegistrationCanChangeItsSchemaAndLegacyNoFormAppsRemainNoForm() async throws {
        let fixture = try IntakeHTTPFixture()
        defer { fixture.stop() }
        let client = fixture.client
        let apps = try await client.apps()
        let novel = try XCTUnwrap(apps.apps.first { $0.app == "novel" })
        let session = try await client.beginProviderIntake(app: novel, initiationID: fixture.initiation,
                                                          locale: .vietnamese, isCurrent: { true })
        let form = try requireForm(try await client.providerIntake(session, isCurrent: { true }))
        XCTAssertEqual(form.fields.map(\.required), [true, false])
        XCTAssertEqual(form.fields[0].label, "Màu chỉ")
        XCTAssertTrue(form.invalidFields(in: ["thread_color": "teal"]).isEmpty)
        let changed = try requireForm(try await client.submitProviderIntake(
            session, form: form, values: ["thread_color": "teal", "collection_notes": "  "], isCurrent: { true }
        ))
        XCTAssertEqual(changed.fields.map(\.name), ["thread_color", "due_date"])
        XCTAssertEqual(changed.fields[0].label, "Màu chỉ mới")
        XCTAssertEqual(changed.fields[0].options?.map(\.value), ["plum"])
        XCTAssertEqual(changed.invalidFields(in: ["thread_color": "teal"]), ["thread_color", "due_date"])

        for slug in ["andy", "skinexa"] {
            let app = try XCTUnwrap(apps.apps.first { $0.app == slug })
            XCTAssertNil(app.intakeProfile)
            let setup = try await client.appBotStatus(slug: slug)
            XCTAssertEqual(AppStartPolicy.mode(for: app, status: setup), slug == "skinexa" ? .guest : .linked)
            let status = try await client.appIntake(slug: slug)
            XCTAssertTrue(status.complete)
            XCTAssertTrue(status.fields.isEmpty)
            XCTAssertTrue(AppOnboardingPolicy.acceptsIntake(status, for: slug))
        }
        let evidence = try await fixture.evidence()
        XCTAssertEqual(evidence.errors, [])
        XCTAssertEqual(evidence.provider_requests, ["GET novel", "POST novel"])
    }

    func testRefusesUnknownProfileExpirationOriginChangesUnsupportedSchemaAndSwitchedAccount() async throws {
        let fixture = try IntakeHTTPFixture()
        defer { fixture.stop() }
        let client = fixture.client
        let apps = try await client.apps()
        for slug in ["unknown", "expired", "wrong-origin", "platform-origin"] {
            let app = try XCTUnwrap(apps.apps.first { $0.app == slug })
            let expected: NativeDomainClientFailure = slug == "unknown" ? .invalidRequest : .invalidResponse
            await expectFailure(expected) {
                try await client.beginProviderIntake(app: app, initiationID: fixture.initiation,
                                                     locale: .vietnamese, isCurrent: { true })
            }
        }
        let drifting = try XCTUnwrap(apps.apps.first { $0.app == "refresh-drift" })
        let pinned = try await client.beginProviderIntake(app: drifting, initiationID: fixture.initiation,
                                                         locale: .vietnamese, isCurrent: { true })
        await expectFailure(NativeDomainClientFailure.invalidResponse) {
            try await client.beginProviderIntake(app: drifting, initiationID: fixture.initiation,
                                                 locale: .vietnamese, resuming: pinned, isCurrent: { true })
        }
        for slug in ["wrong-binding", "unknown-schema", "redirect", "novel"] {
            let app = try XCTUnwrap(apps.apps.first { $0.app == slug })
            let session = try await client.beginProviderIntake(app: app, initiationID: fixture.initiation,
                                                              locale: .vietnamese, isCurrent: { true })
            if slug == "novel" {
                let form = try requireForm(try await client.providerIntake(session, isCurrent: { true }))
                await expectFailure(NativeDispatchBlocked()) {
                    try await client.submitProviderIntake(
                        session, form: form, values: ["thread_color": "teal"], isCurrent: { false }
                    )
                }
            } else {
                await expectFailure(NativeDomainClientFailure.invalidResponse) {
                    try await client.providerIntake(session, isCurrent: { true })
                }
            }
        }
        let evidence = try await fixture.evidence()
        XCTAssertEqual(evidence.errors, [])
        XCTAssertEqual(evidence.provider_requests, ["GET wrong-binding", "GET unknown-schema", "GET redirect", "GET novel"])
        XCTAssertFalse(evidence.requests.contains(where: { $0.hasSuffix("/bot/intake") }))
        XCTAssertFalse(evidence.requests.contains(where: { $0.contains("redirect-target") || $0.hasSuffix("unknown/manifest") }))
    }

    private func requireForm(_ state: ProviderIntakeState) throws -> ProviderIntakeForm {
        guard case .form(let form) = state else { throw IntakeFixtureError.unexpectedState }
        return form
    }

    private func requireReceipt(_ state: ProviderIntakeState) throws -> ProviderIntakeReceipt {
        guard case .complete(let receipt) = state else { throw IntakeFixtureError.unexpectedState }
        return receipt
    }

    private func expectFailure<E: Error & Equatable, Value>(_ expected: E, file: StaticString = #filePath,
                                                            line: UInt = #line,
                                                            _ operation: () async throws -> Value) async {
        do {
            _ = try await operation()
            XCTFail("Expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? E, expected, file: file, line: line)
        }
    }
}

private enum IntakeFixtureError: Error {
    case noPorts, unexpectedState, unsupportedOrigin
}

@MainActor
private final class IntakeHTTPFixture {
    struct Ports: Decodable { let atum: Int; let provider: Int }
    struct Evidence: Decodable {
        let errors: [String]
        let requests: [String]
        let provider_requests: [String]
        let moon_writes: Int
        let completion_attempts: Int
        let provider_backchannel: Int
    }

    let initiation = try! NativeID("00000000-0000-4000-8000-000000000002")
    let process = Process()
    let ports: Ports
    let client: NativeDomainClient

    init() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [root.appendingPathComponent("scripts/fixtures/provider-direct-intake.py").path]
        let stdout = Pipe()
        process.standardOutput = stdout
        try process.run()
        do {
            var line = Data()
            while let byte = try stdout.fileHandleForReading.read(upToCount: 1)?.first, byte != 10 {
                line.append(byte)
                guard line.count < 256 else { throw IntakeFixtureError.noPorts }
            }
            ports = try JSONDecoder().decode(Ports.self, from: line)
        } catch {
            process.terminate()
            throw error
        }
        IntakeLoopbackProtocol.setPorts(ports)
        client = NativeDomainClient(testAuthorization: { _ in "fixture-atum-account" },
                                    protocolClasses: [IntakeLoopbackProtocol.self])
    }

    func stop() {
        process.terminate()
        process.waitUntilExit()
    }

    func evidence() async throws -> Evidence {
        let url = URL(string: "http://127.0.0.1:\(ports.atum)/fixture/evidence")!
        let (data, _) = try await URLSession.shared.data(from: url)
        return try JSONDecoder().decode(Evidence.self, from: data)
    }
}

/// The production client still builds and validates canonical HTTPS URLs.
/// This existing test seam maps only the two fixture origins to local TCP
/// listeners and reports the HTTP status under the original URL.
private final class IntakeLoopbackProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var ports: IntakeHTTPFixture.Ports?
    private let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)

    static func setPorts(_ ports: IntakeHTTPFixture.Ports) {
        lock.withLock { self.ports = ports }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let ports = Self.lock.withLock({ Self.ports }),
              var target = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return fail()
        }
        let port: Int
        switch (target.scheme, target.host, target.port) {
        case ("https", "api.atumplatform.com", nil): port = ports.atum
        case ("https", "provider.example.invalid", ports.provider): port = ports.provider
        default: return fail()
        }
        target.scheme = "http"
        target.host = "127.0.0.1"
        target.port = port
        var input = request
        input.url = target.url
        if let stream = request.httpBodyStream, request.httpBody == nil {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4_096)
            var body = Data()
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count >= 0 else { return fail() }
                if count == 0 { break }
                body.append(contentsOf: buffer.prefix(count))
            }
            input.httpBody = body
        }
        session.dataTask(with: input) { [weak self] data, response, error in
            guard let self else { return }
            if let error {
                self.client?.urlProtocol(self, didFailWithError: error)
                return
            }
            guard let http = response as? HTTPURLResponse,
                  let logical = HTTPURLResponse(url: url, statusCode: http.statusCode, httpVersion: "HTTP/1.1",
                                                headerFields: http.allHeaderFields as? [String: String]) else {
                return self.fail()
            }
            self.client?.urlProtocol(self, didReceive: logical, cacheStoragePolicy: .notAllowed)
            if let data { self.client?.urlProtocol(self, didLoad: data) }
            self.client?.urlProtocolDidFinishLoading(self)
        }.resume()
    }

    override func stopLoading() { session.invalidateAndCancel() }

    private func fail() { client?.urlProtocol(self, didFailWithError: IntakeFixtureError.unsupportedOrigin) }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
#endif
