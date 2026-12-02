import AuthenticationServices
import UIKit
import AtumNativeAPI

/// A fixed, non-sensitive classification of failures produced by
/// `ASWebAuthenticationSession` itself. Provider callbacks continue to use
/// `OIDCFailure`, so diagnostics can distinguish an OS/browser failure from a
/// standards-level OAuth rejection without retaining an NSError or URL.
enum MASWebAuthFailure: Error, Equatable {
    case cancelled
    case presentationContextNotProvided
    case presentationContextInvalid
    case systemFailure
    case callbackMalformed
    case callbackSchemeMismatch
    case callbackHostMismatch
    case callbackExplicitPort
    case callbackUserInfo
    case callbackFragment
    case callbackPathMismatch
    case callbackCodeMissing
    case callbackCodeInvalid
    case callbackInvalidUnclassified
}

/// Live MAS browser adapter. Requires delivered static clients and the
/// associated webcredentials/applinks entitlement.
@MainActor final class MASWebAuthPresenter: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let anchor: ASPresentationAnchor
    private let flows: OIDCFlows
    private var session: ASWebAuthenticationSession?
    private var attempt: UUID?
    private var complete: ((Result<URL, any Error>) -> Void)?

    init(anchor: ASPresentationAnchor, flows: OIDCFlows) { self.anchor = anchor; self.flows = flows }

    func signIn(clients: MASPublicClients, metadata: MASMetadata, transport: MASHTTP = MASHTTP(),
                revocations: OIDCRevocationJournal? = nil) -> OIDCSignIn {
        OIDCSignIn(clients: clients, metadata: metadata, flows: flows, transport: transport, revocations: revocations) { [self] flow in
            try await authorize(flow)
        }
    }

    /// `ephemeral`: no MAS or provider cookies (account deletion's fresh
    /// sign-in, D1 native profile P1). Sign-in keeps the shared session.
    func authorize(_ flow: OIDCFlow, ephemeral: Bool = false) async throws -> OIDCAcceptedCallback {
        guard session == nil else { throw OIDCFailure.browserBusy }
        guard flows.isIssued(flow.state) else { throw OIDCFailure.unknownOrUsedState }
        do {
            return try await present(flow.authorizationURL, ephemeral: ephemeral) { url in
                do { return try self.flows.consume(url, expectedState: flow.state) }
                catch OIDCFailure.invalidCallback { throw Self.classifyInvalidCallback(url) }
            }
        } catch {
            // Also handles cancellation before the browser/continuation exists.
            flows.cancel(flow.state)
            throw error
        }
    }

    #if DEBUG
    func authorizeSDK(_ url: URL, state: String, issuer: String, ephemeral: Bool) async throws -> URL {
        try await present(url, ephemeral: ephemeral) { callback in
            guard var parts = URLComponents(url: callback, resolvingAgainstBaseURL: false),
                  parts.scheme == "https", parts.host == MASPublicClients.callback.host,
                  parts.port == nil, parts.user == nil, parts.password == nil,
                  parts.percentEncodedPath == MASPublicClients.callback.path else {
                throw Self.classifyInvalidCallback(callback)
            }
            let items = parts.queryItems ?? []
            guard items.count <= 16, Set(items.map(\.name)).count == items.count,
                  items.first(where: { $0.name == "state" })?.value == state else {
                throw OIDCFailure.unknownOrUsedState
            }
            if let supplied = items.first(where: { $0.name == "iss" }), supplied.value != issuer {
                throw OIDCFailure.invalidCallback
            }
            if let error = items.first(where: { $0.name == "error" }) {
                guard !items.contains(where: { $0.name == "code" }) else { throw OIDCFailure.invalidCallback }
                if error.value == "access_denied" { throw OIDCFailure.authorizationDenied }
                throw OIDCFailure.providerResponseInvalid
            }
            guard let code = items.first(where: { $0.name == "code" })?.value,
                  (1...8192).contains(code.utf8.count),
                  !code.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
                throw OIDCFailure.invalidCallback
            }
            parts.fragment = nil
            guard let checked = parts.url else { throw OIDCFailure.invalidCallback }
            return checked
        }
    }
    #endif

    private func present<T: Sendable>(_ url: URL, ephemeral: Bool = false,
                                      accept: @escaping (URL) throws -> T) async throws -> T {
        guard session == nil else { throw OIDCFailure.browserBusy }
        guard anchor.isKeyWindow, anchor.windowScene?.activationState == .foregroundActive else {
            throw OIDCFailure.browserUnavailable
        }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { pending in
                attempt = id
                complete = { result in pending.resume(with: result.flatMap { callback in Result { try accept(callback) } }) }
                let browser = ASWebAuthenticationSession(url: url,
                    callback: .https(host: MASPublicClients.callback.host!, path: MASPublicClients.callback.path)) { [weak self] url, error in
                    // Provider/OS errors and callback URLs never enter diagnostics.
                    let failure = Self.browserFailure(error)
                    Task { @MainActor in self?.finish(id, url: url, failure: failure) }
                }
                browser.presentationContextProvider = self
                browser.prefersEphemeralWebBrowserSession = ephemeral
                session = browser
                if !browser.start() {
                    finish(id, url: nil, failure: OIDCFailure.browserUnavailable)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel(expected: id) }
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { anchor }

    func cancel() { if let attempt { cancel(expected: attempt) } }
    private func cancel(expected: UUID) {
        guard expected == attempt else { return }
        let browser = session
        finish(expected, url: nil, failure: MASWebAuthFailure.cancelled)
        browser?.cancel()
    }
    private func finish(_ id: UUID, url: URL?, failure: any Error) {
        guard id == attempt, let complete else { return }
        session = nil; attempt = nil; self.complete = nil
        complete(url.map(Result.success) ?? .failure(failure))
    }

    nonisolated private static func browserFailure(_ error: (any Error)?) -> MASWebAuthFailure {
        guard let error else { return .systemFailure }
        let nsError = error as NSError
        guard nsError.domain == ASWebAuthenticationSessionError.errorDomain,
              let code = ASWebAuthenticationSessionError.Code(rawValue: nsError.code) else {
            return .systemFailure
        }
        return switch code {
        case .canceledLogin: .cancelled
        case .presentationContextNotProvided: .presentationContextNotProvided
        case .presentationContextInvalid: .presentationContextInvalid
        @unknown default: .systemFailure
        }
    }

    /// Mirrors only the two `OIDCFlows.consume` branches which can emit
    /// `invalidCallback`. Values are compared in memory and never retained.
    nonisolated private static func classifyInvalidCallback(_ callback: URL) -> MASWebAuthFailure {
        guard let url = URLComponents(url: callback, resolvingAgainstBaseURL: false) else {
            return .callbackMalformed
        }
        guard url.scheme == "https" else { return .callbackSchemeMismatch }
        guard url.host == MASPublicClients.callback.host else { return .callbackHostMismatch }
        guard url.port == nil else { return .callbackExplicitPort }
        guard url.user == nil, url.password == nil else { return .callbackUserInfo }
        guard url.fragment == nil else { return .callbackFragment }
        guard url.percentEncodedPath == MASPublicClients.callback.path else {
            return .callbackPathMismatch
        }
        guard let code = (url.queryItems ?? []).first(where: { $0.name == "code" })?.value else {
            return .callbackCodeMissing
        }
        guard (1...8192).contains(code.utf8.count),
              !code.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return .callbackCodeInvalid
        }
        return .callbackInvalidUnclassified
    }
}
