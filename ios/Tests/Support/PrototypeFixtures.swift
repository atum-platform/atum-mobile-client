import AtumDesign
import AtumNativeAPI
import Foundation

/// P2-only synthetic provider material. No network calls or deployment claims.
struct NativeAPIFixtures {
    struct Manifest: Decodable {
        struct Fixture: Decodable {
            let file, message, expect, sha256: String
        }
        let contractId, providerCommit, packSHA256: String
        let version: Int
        let fixtures: [Fixture]
    }
    let manifest: Manifest
    init() throws {
        manifest = try JSONDecoder().decode(Manifest.self, from: Self.resource("manifest.json"))
    }
    func data(_ name: String) throws -> Data {
        guard manifest.fixtures.contains(where: { $0.file == name }) else { throw ContractViolation.invalidValue }
        return try Self.resource(name)
    }
    func decode<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
        try NativeAPI.decode(type, from: data(name))
    }
    private static func resource(_ name: String) throws -> Data {
        guard let url = Bundle.module.url(forResource: "provider-native-v1", withExtension: nil)?
            .appendingPathComponent(name) else { throw ContractViolation.invalidValue }
        return try Data(contentsOf: url)
    }
}

/// These placeholders are for conformance; never use them for real sign-in.
struct NativeAuthFixtures {
    let manifest: NativeTurnFixtures.Manifest
    init() throws {
        manifest = try JSONDecoder().decode(NativeTurnFixtures.Manifest.self, from: Self.resource("manifest.json"))
    }
    func data(_ name: String) throws -> Data {
        guard manifest.fixtures.contains(where: { $0.file == name }) else { throw ContractViolation.invalidValue }
        return try Self.resource(name)
    }
    private static func resource(_ name: String) throws -> Data {
        guard let url = Bundle.module.url(forResource: "provider-auth-v1", withExtension: nil)?
            .appendingPathComponent(name) else { throw ContractViolation.invalidValue }
        return try Data(contentsOf: url)
    }
}

/// Synthetic contract-e samples. No deletion endpoint or authority is enabled.
struct NativeDeletionFixtures {
    let manifest: NativeAPIFixtures.Manifest
    init() throws {
        manifest = try JSONDecoder().decode(NativeAPIFixtures.Manifest.self, from: Self.resource("manifest.json"))
    }
    func data(_ name: String) throws -> Data {
        guard manifest.fixtures.contains(where: { $0.file == name }) else { throw ContractViolation.invalidValue }
        return try Self.resource(name)
    }
    private static func resource(_ name: String) throws -> Data {
        guard let url = Bundle.module.url(forResource: "provider-deletion-v1", withExtension: nil)?
            .appendingPathComponent(name) else { throw ContractViolation.invalidValue }
        return try Data(contentsOf: url)
    }
}

/// Account-scoped P2 fixture projections. Upstream bytes are retained separately.
struct NativeFixtureAccount {
    let wallet: WalletResponse
    let history: WalletHistoryResponse
    let historyLastPage: WalletHistoryResponse
    let agents: AgentsResponse
    let currentAlias: AliasCurrentResponse
    private let fixtures: NativeAPIFixtures

    init() throws {
        fixtures = try NativeAPIFixtures()
        wallet = try fixtures.decode(WalletResponse.self, "wallet.response.json")
        history = try fixtures.decode(WalletHistoryResponse.self, "wallet-history.response.json")
        historyLastPage = try fixtures.decode(WalletHistoryResponse.self, "wallet-history-last-page.response.json")
        agents = try fixtures.decode(AgentsResponse.self, "agents.response.json")
        currentAlias = try fixtures.decode(AliasCurrentResponse.self, "alias-current.response.json")
    }
    var handle: String? {
        if case .assigned(let handle, _) = currentAlias { return "@" + handle.rawValue }
        return nil
    }
    func historyPage(after cursor: String) throws -> WalletHistoryResponse {
        guard cursor == history.next else { throw ContractViolation.invalidValue }
        return historyLastPage
    }
    func walletRead(state: String) throws -> NativeRead<WalletResponse> {
        var read = NativeRead<WalletResponse>()
        if state == "loading" { return read }
        if state == "out-of-protons" || state == "low-protons" {
            var object = try JSONSerialization.jsonObject(with: fixtures.data("wallet.response.json")) as! [String: Any]
            let amount = state == "out-of-protons" ? 0 : 8_000_000
            object["balances"] = ["available": amount, "paid": amount, "earned": 0, "promo": 0, "held": 0]
            read.receive(try NativeAPI.decode(WalletResponse.self, from: JSONSerialization.data(withJSONObject: object)))
        } else { read.receive(wallet) }
        switch state {
        case "offline": read.fail(.offline)
        case "error", "denied": read.fail(.failed)
        case "unavailable": read.fail(.unavailable)
        default: break
        }
        return read
    }
}

/// Immutable, synthetic contract-b samples; no push registration or APNs proof.
struct NativePushFixtures {
    let manifest: NativeAPIFixtures.Manifest
    init() throws {
        manifest = try JSONDecoder().decode(NativeAPIFixtures.Manifest.self, from: Self.resource("manifest.json"))
    }
    func data(_ name: String) throws -> Data {
        guard manifest.fixtures.contains(where: { $0.file == name }) else { throw ContractViolation.invalidValue }
        return try Self.resource(name)
    }
    private static func resource(_ name: String) throws -> Data {
        guard let url = Bundle.module.url(forResource: "provider-push-v1", withExtension: nil)?
            .appendingPathComponent(name) else { throw ContractViolation.invalidValue }
        return try Data(contentsOf: url)
    }
}

struct NativeTurnFixtures {
    struct Manifest: Decodable {
        struct Fixture: Decodable {
            let file, expect, sha256: String
            let message, machine: String?
        }
        let contractId, providerCommit, packSHA256: String
        let fixtures: [Fixture]
    }
    let manifest: Manifest
    let answer: AgentAnswer
    let notice: AgentStatusNotice
    init() throws {
        manifest = try JSONDecoder().decode(Manifest.self, from: Self.resource("manifest.json"))
        answer = try AgentTurns.answer(Self.resource("answer.content.json"))
        notice = try AgentTurns.notice(Self.resource("status-notice.content.json"))
    }
    func data(_ name: String) throws -> Data {
        guard manifest.fixtures.contains(where: { $0.file == name }) else { throw ContractViolation.invalidValue }
        return try Self.resource(name)
    }
    private static func resource(_ name: String) throws -> Data {
        guard let url = Bundle.module.url(forResource: "provider-turns-v1", withExtension: nil)?
            .appendingPathComponent(name) else { throw ContractViolation.invalidValue }
        return try Data(contentsOf: url)
    }
}

/// Typed P2 fixtures derived from the approved catalog. Never a live API model.
struct PrototypeCatalog: Decodable, Sendable {
    struct Text: Decodable, Sendable {
        enum Argument: Decodable, Sendable {
            case text(String), number(Int64)
            init(from decoder: Decoder) throws {
                let value = try decoder.singleValueContainer()
                if let number = try? value.decode(Int64.self) { self = .number(number) }
                else { self = .text(try value.decode(String.self)) }
            }
            var copyArgument: AtumCopy.Argument {
                switch self { case let .text(value): .text(value); case let .number(value): .number(value) }
            }
        }
        let key: String?
        let literal: String?
        let arguments: [Argument]?

        func resolve(using copy: AtumCopy, locale: String) throws -> String {
            if let key { return try copy.text(key, locale: locale, arguments: (arguments ?? []).map(\.copyArgument)) }
            guard let literal else { throw CatalogError.invalidText }
            return literal
        }
    }
    struct Row: Decodable, Sendable {
        let label: Text
        let detail: Text
        let value: Text
        let route: String
        let style: String
    }
    struct State: Decodable, Identifiable, Sendable {
        let id: String
        let studyLabel: String
        let text: Text
        let actions: [Row]
    }
    struct Screen: Decodable, Identifiable, Sendable {
        let id: String
        let family: String
        let kind: String
        let title: Text
        let body: Text
        let rows: [Row]
        let inputs: [Row]
        let actions: [Row]
        let states: [State]
    }
    enum CatalogError: Error { case missingResource, invalidText, missingScreen(String), missingState(String) }

    let schemaVersion: Int
    let approvedDesignCommit: String
    let sourceSHA256: String
    let uiCopy: [String: Text]
    let screens: [Screen]

    static func load() throws -> PrototypeCatalog {
        guard let url = Bundle.module.url(forResource: "native-catalog", withExtension: "json") else {
            throw CatalogError.missingResource
        }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }
    func screen(_ id: String) throws -> Screen {
        guard let screen = screens.first(where: { $0.id == id }) else { throw CatalogError.missingScreen(id) }
        return screen
    }
    func state(_ id: String, in screen: String) throws -> State {
        guard let state = try self.screen(screen).states.first(where: { $0.id == id }) else { throw CatalogError.missingState(id) }
        return state
    }
}
