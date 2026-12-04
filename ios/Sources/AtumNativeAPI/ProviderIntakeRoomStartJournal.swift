import Foundation

/// Retains the idempotency UUID for an unresolved canonical Start. The server
/// binding already identifies the intake attempt and exact ready link.
@MainActor public struct ProviderIntakeRoomStartJournal {
    private struct Entry: Codable {
        let binding: ProviderDirectIntake.Binding
        let requestID: UUID
    }

    private struct State: Codable {
        let account: UUID
        var apps: [String: Entry]
    }

    private let file: URL

    public init(file: URL) { self.file = file }

    public func activate(account: UUID?) throws {
        guard let state = try read(), state.account != account else { return }
        try FileManager.default.removeItem(at: file)
    }

    public func reconcile(account: UUID, catalog: AppCatalogResponse) throws {
        guard var state = try read(), state.account == account else { return }
        let before = state.apps.count
        state.apps = state.apps.filter { appID, entry in
            catalog.apps.contains {
                $0.appID.rawValue == appID && $0.intakeProfile == ProviderDirectIntake.profile
                    && $0.appVersionID.rawValue == entry.binding.appVersionID.rawValue
            }
        }
        if state.apps.count != before { try write(state) }
    }

    public func reconcile(account: UUID, app: AppDescriptor, setup: ProviderIntakeSetup) throws {
        let appID = app.appID.rawValue
        guard let entry = try entry(account: account, appID: appID) else { return }
        let wrongVersion = entry.binding.appVersionID.rawValue != app.appVersionID.rawValue
        switch setup {
        case .ready(let initiation) where entry.binding.initiationID == initiation && !wrongVersion: return
        case .waiting where !wrongVersion: return
        default:
            try clear(account: account, appID: appID, binding: entry.binding)
        }
    }

    public func reconcile(account: UUID, app: AppDescriptor, session: ProviderIntakeSession) throws {
        let appID = app.appID.rawValue
        guard let entry = try entry(account: account, appID: appID),
              entry.binding != session.authority.binding else { return }
        try clear(account: account, appID: appID, binding: entry.binding)
    }

    func requestID(account: UUID, appID: String, binding: ProviderDirectIntake.Binding) throws -> UUID {
        var state = try read() ?? State(account: account, apps: [:])
        if state.account != account { state = State(account: account, apps: [:]) }
        if let existing = state.apps[appID], existing.binding == binding { return existing.requestID }
        let id = UUID()
        state.apps[appID] = Entry(binding: binding, requestID: id)
        try write(state)
        return id
    }

    func clear(account: UUID, appID: String, binding: ProviderDirectIntake.Binding) throws {
        guard var state = try read(), state.account == account,
              state.apps[appID]?.binding == binding else { return }
        state.apps[appID] = nil
        try write(state)
    }

    private func entry(account: UUID, appID: String) throws -> Entry? {
        guard let state = try read(), state.account == account else { return nil }
        return state.apps[appID]
    }

    private func read() throws -> State? {
        do {
            return try NativeAPI.decode(State.self, from: Data(contentsOf: file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    private func write(_ state: State) throws {
        if state.apps.isEmpty {
            try FileManager.default.removeItem(at: file)
            return
        }
        let directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(state)
        #if os(iOS)
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: file, options: .atomic)
        #endif
    }
}
