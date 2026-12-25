import AtumExtensionCore
import Foundation

/// Coalesces concurrent 401 forced bearer refreshes for the same rejected token
/// into a single flight so parallel callers never trigger redundant rotations.
@MainActor
public final class AtumSingleFlightBearerRefresh {
    private var flights: [(rejection: MatrixBearerRejection, flight: MobileSharedFlight<String>)] = []

    public init() {}

    public func refresh(
        rejecting rejectedToken: String,
        perform: @escaping @MainActor @Sendable (MatrixBearerRejection) async throws -> String
    ) async throws -> String {
        try Task.checkCancellation()
        if let active = flights.first(where: { $0.rejection.matches(rejectedToken) }),
           let token = try await active.flight.joinIfRunning() {
            return token
        }
        let rejection = MatrixBearerRejection(accessToken: rejectedToken)
        let flight = MobileSharedFlight<String>()
        flights.append((rejection, flight))
        return try await flight.run {
            defer { self.flights.removeAll { $0.flight === flight } }
            return try await perform(rejection)
        }
    }
}

public extension AtumHTTPTransport {
    /// Executes an authenticated request with `NativeDispatchGate` enforcement,
    /// bearer validation/injection, and single-flight 401 forced-refresh retry.
    @MainActor
    static func sendAuthorized(
        policy: AtumHTTPRequestPolicy = .default,
        isCurrent: @MainActor () -> Bool = { true },
        singleFlight: AtumSingleFlightBearerRefresh? = nil,
        authorize: @escaping @MainActor @Sendable (MatrixBearerRejection?) async throws -> String,
        beforeSend: @MainActor () throws -> Void = {},
        shouldRetryUnauthorized: @MainActor (AtumHTTPResponse) -> Bool = { $0.status == 401 },
        onRepeatedUnauthorized: @MainActor (String) -> Void = { _ in },
        buildRequest: (_ bearer: String) throws -> URLRequest
    ) async throws -> AtumHTTPResponse {
        func requireActive() throws {
            guard !Task.isCancelled else { throw AtumHTTPTransportError.cancelled }
            try beforeSend()
            guard isCurrent() else { throw AtumHTTPTransportError.dispatchBlocked }
        }
        func makeRequest(with token: String) throws -> URLRequest {
            let built = try buildRequest(token)
            guard isValidBearerToken(token) else { throw AtumHTTPTransportError.authenticationRefused }
            var request = built
            if request.value(forHTTPHeaderField: "Authorization") == nil {
                request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            }
            request.httpShouldHandleCookies = false
            request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            return request
        }

        try requireActive()
        let token = try await authorize(nil)
        try requireActive()
        let first = try await send(try makeRequest(with: token), policy: policy, beforeSend: requireActive)
        guard shouldRetryUnauthorized(first) else { return first }

        try requireActive()
        let refreshed: String = if let singleFlight {
            try await singleFlight.refresh(rejecting: token) { try await authorize($0) }
        } else {
            try await authorize(MatrixBearerRejection(accessToken: token))
        }
        try requireActive()
        let second = try await send(try makeRequest(with: refreshed), policy: policy, beforeSend: requireActive)
        if shouldRetryUnauthorized(second), isCurrent() { onRepeatedUnauthorized(refreshed) }
        return second
    }
}
