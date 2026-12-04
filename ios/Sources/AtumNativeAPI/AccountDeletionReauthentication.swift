import CryptoKit
import Foundation
import Security

/// Deletion's fresh sign-in (D1 native profile, P1): a new OAuth grant for
/// the same client as the account's bearer, with `prompt=login` and the
/// server's one-use nonce, in a cookie-free browser. Only the verified ID
/// token leaves this type; the grant's tokens are revoked once the request
/// has been sent (contract §3.2), through the durable revocation journal
/// when one is supplied.
@MainActor public struct AccountDeletionReauthentication {
    public typealias Authorize = @MainActor (OIDCFlow) async throws -> OIDCAcceptedCallback

    let clientID: String
    let metadata: MASMetadata
    let transport: MASHTTP
    let revocations: OIDCRevocationJournal?
    let flows: OIDCFlows
    let authorize: Authorize

    /// `clientID` must be the client the domain bearer was issued to: the
    /// combined Matrix client or the domain client. The server compares the
    /// ID token's audience with the bearer's client.
    public init(clientID: String, metadata: MASMetadata, transport: MASHTTP,
                revocations: OIDCRevocationJournal?, flows: OIDCFlows, authorize: @escaping Authorize) {
        self.clientID = clientID; self.metadata = metadata; self.transport = transport
        self.revocations = revocations; self.flows = flows; self.authorize = authorize
    }

    public func proof(nonce: String) async throws -> AccountDeletionReauthProof {
        let flow: OIDCFlow
        do { flow = try flows.beginReauthentication(clientID: clientID, nonce: nonce, metadata: metadata) }
        catch { throw AccountDeletionReauthFailure.failed }
        defer { flows.cancel(flow.state) }
        let callback: OIDCAcceptedCallback
        do { callback = try await authorize(flow) }
        // The app maps the browser's own cancel to `.cancelled` (its
        // `MASWebAuthFailure` type lives in the app target).
        catch let failure as AccountDeletionReauthFailure { throw failure }
        catch OIDCFailure.authorizationDenied { throw AccountDeletionReauthFailure.cancelled }
        catch { throw AccountDeletionReauthFailure.failed }
        guard callback.flow.state == flow.state, callback.flow.clientID == clientID,
              callback.flow.nonce == nonce else { throw AccountDeletionReauthFailure.failed }
        var issued: OIDCRevocationGrant?
        let delivery: MASCodeDelivery
        let transport = transport, metadata = metadata, revocations = revocations
        do {
            delivery = try await transport.exchange(callback, metadata: metadata) { issued = $0 }
        } catch {
            if let issued { await Self.discard(issued, metadata: metadata, transport: transport, revocations: revocations) }
            throw AccountDeletionReauthFailure.failed
        }
        guard let token = delivery.grant.response.idToken else {
            if let issued { await Self.discard(issued, metadata: metadata, transport: transport, revocations: revocations) }
            throw AccountDeletionReauthFailure.failed
        }
        let grant = issued
        return AccountDeletionReauthProof(idToken: token) {
            if let grant { await Self.discard(grant, metadata: metadata, transport: transport, revocations: revocations) }
        }
    }

    private static func discard(_ grant: OIDCRevocationGrant, metadata: MASMetadata, transport: MASHTTP,
                                revocations: OIDCRevocationJournal?) async {
        if let revocations { await revocations.cleanUp(grant, metadata: metadata, using: transport) }
        else { try? await transport.revoke(grant, metadata: metadata) }
    }
}

/// Keychain custody of the signed-out receipt. It outlives sign-out on
/// purpose (contract §3.4): local sign-out purges only its own services.
/// This device only; never synchronised.
public struct AccountDeletionReceiptKeychain: Sendable {
    public static let service = MobileRealm.current.custodyName("com.atum.mobile.account-deletion.receipt")
    static let account = "receipt"
    public init() {}

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: Self.account,
         kSecAttrSynchronizable as String: false]
    }

    public func save(_ receipt: AccountDeletionReceipt) throws {
        let data = try JSONEncoder().encode(receipt)
        let update = SecItemUpdate(query as CFDictionary,
                                   [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw AccountDeletionReceiptKeychainFailure(status: update) }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw AccountDeletionReceiptKeychainFailure(status: status) }
    }

    /// Nil when there is none or it can't be read (never throws: a damaged
    /// item must not stop the welcome screen).
    public func load() -> AccountDeletionReceipt? {
        var read = query
        read[kSecMatchLimit as String] = kSecMatchLimitOne
        read[kSecReturnData as String] = true
        var value: CFTypeRef?
        guard SecItemCopyMatching(read as CFDictionary, &value) == errSecSuccess, let data = value as? Data,
              data.count <= 4_096,
              let stored = try? JSONDecoder().decode(StoredReceipt.self, from: data) else { return nil }
        return AccountDeletionReceipt(requestID: stored.requestID, statusToken: stored.statusToken,
                                      completesBy: stored.completesBy)
    }

    public func remove() {
        SecItemDelete(query as CFDictionary)
    }

    /// Re-validates on read: a tampered item is no receipt.
    private struct StoredReceipt: Decodable {
        let requestID: String, statusToken: String, completesBy: Int64
    }
}

public struct AccountDeletionReceiptKeychainFailure: Error, Equatable {
    public let status: OSStatus
}

/// Keychain custody of sent deletion requests whose answer may be lost
/// (fix round r19): the bearer and the exact bytes, which together are the
/// only way to recover the receipt once the server has fenced the account.
/// The same pattern as `AccountDeletionReceiptKeychain`: this device only,
/// readable after first unlock, never synchronised, and not one of the
/// services local sign-out purges (`LocalSignOut.swift`), so it outlives
/// the sign-out that a fenced account forces. One item per account and
/// request (`slot(for:)`), so a second request, or another account's, never
/// overwrites one still waiting for its answer. An item is removed only on
/// its own request's definite answer, and is dropped past
/// `AccountDeletionPendingRequest.maximumAge`.
public struct AccountDeletionPendingKeychain: AccountDeletionPendingCustody {
    public static let service = MobileRealm.current.custodyName("com.atum.mobile.account-deletion.pending")
    static let maximumStoredBytes = 40_960
    /// Bounds a read of the service; a phone holds one or two at most.
    static let maximumRecords = 16
    public init() {}

    /// The item's account attribute: a digest of the Matrix user ID and the
    /// exact bytes (which carry the request's idempotency key), so neither
    /// is stored in the clear as an attribute.
    static func slot(for request: AccountDeletionPendingRequest) -> String {
        var input = Data(request.accountID.utf8)
        input.append(0)
        input.append(request.body)
        return "request." + SHA256.hash(data: input).map { String(format: "%02x", $0) }.joined()
    }

    private func query(slot: String?) -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: Self.service,
                                    kSecAttrSynchronizable as String: false]
        if let slot { query[kSecAttrAccount as String] = slot }
        return query
    }

    public func save(_ request: AccountDeletionPendingRequest) throws {
        let data = try Self.encode(request)
        let query = query(slot: Self.slot(for: request))
        let update = SecItemUpdate(query as CFDictionary,
                                   [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw AccountDeletionReceiptKeychainFailure(status: update) }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw AccountDeletionReceiptKeychainFailure(status: status) }
    }

    public func loadAll() -> [AccountDeletionPendingRequest] {
        Self.newestFirst(slots().compactMap { read($0) })
    }

    /// Removes every item holding the same request, whatever its slot (an
    /// item written by an earlier build used a single shared slot).
    public func remove(_ request: AccountDeletionPendingRequest) {
        for slot in slots() where read(slot)?.isSameRequest(as: request) == true {
            SecItemDelete(query(slot: slot) as CFDictionary)
        }
    }

    private func slots() -> [String] {
        var list = query(slot: nil)
        list[kSecMatchLimit as String] = kSecMatchLimitAll
        list[kSecReturnAttributes as String] = true
        var value: CFTypeRef?
        guard SecItemCopyMatching(list as CFDictionary, &value) == errSecSuccess,
              let items = value as? [[String: Any]] else { return [] }
        return Array(items.compactMap { $0[kSecAttrAccount as String] as? String }.prefix(Self.maximumRecords))
    }

    private func read(_ slot: String) -> AccountDeletionPendingRequest? {
        var read = query(slot: slot)
        read[kSecMatchLimit as String] = kSecMatchLimitOne
        read[kSecReturnData as String] = true
        var value: CFTypeRef?
        guard SecItemCopyMatching(read as CFDictionary, &value) == errSecSuccess, let data = value as? Data else {
            return nil
        }
        return Self.decode(data)
    }

    static func newestFirst(_ requests: [AccountDeletionPendingRequest]) -> [AccountDeletionPendingRequest] {
        requests.sorted { $0.savedAt > $1.savedAt }
    }

    /// Re-validates on read: a tampered or oversized item is no request.
    static func decode(_ data: Data) -> AccountDeletionPendingRequest? {
        guard data.count <= maximumStoredBytes, let stored = try? JSONDecoder().decode(Stored.self, from: data),
              stored.savedAt.isFinite else { return nil }
        return AccountDeletionPendingRequest(bearer: stored.bearer, body: stored.body, accountID: stored.accountID,
                                             savedAt: Date(timeIntervalSince1970: stored.savedAt))
    }

    static func encode(_ request: AccountDeletionPendingRequest) throws -> Data {
        try JSONEncoder().encode(Stored(bearer: request.bearer, body: request.body, accountID: request.accountID,
                                        savedAt: request.savedAt.timeIntervalSince1970))
    }

    private struct Stored: Codable {
        let bearer: String, body: Data, accountID: String, savedAt: Double
    }
}
