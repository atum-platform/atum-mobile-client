import Foundation

/// Phone-local presentation state for the model picker. Favorites grant no
/// authority and never leave this device. The storage scope keeps one Matrix
/// account and one exact server-authored destination independent from every
/// other account and Mac.
public struct ModelPickerPreferences: Equatable, Sendable {
    public static let maximumFavorites = 200

    public let favorites: [String]

    public init(favorites: [String] = []) {
        var seen = Set<String>()
        var bounded: [String] = []
        bounded.reserveCapacity(min(favorites.count, Self.maximumFavorites))
        for favorite in favorites where Self.validFavoriteID(favorite) && seen.insert(favorite).inserted {
            bounded.append(favorite)
            if bounded.count == Self.maximumFavorites { break }
        }
        self.favorites = bounded
    }

    public func toggling(_ favoriteID: String) -> ModelPickerPreferences {
        guard Self.validFavoriteID(favoriteID) else { return self }
        if favorites.contains(favoriteID) {
            return ModelPickerPreferences(favorites: favorites.filter { $0 != favoriteID })
        }
        return ModelPickerPreferences(favorites: [favoriteID] + favorites)
    }

    /// Returns visible favorites without rewriting storage. A temporarily
    /// unavailable route therefore keeps its star for a later catalog read.
    public func visible(in availableFavoriteIDs: Set<String>) -> [String] {
        favorites.filter(availableFavoriteIDs.contains)
    }

    fileprivate static func validFavoriteID(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 4_096 && value == value.trimmingCharacters(in: .whitespacesAndNewlines)
            && value.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }
}

/// A bounded UserDefaults codec. Invalid scopes, malformed JSON, duplicate
/// entries, unknown fields, and oversized payloads all read as empty.
public struct ModelPickerPreferencesStore {
    private static let version = 1
    private static let maximumBytes = 1_000_000
    private static let keyPrefix = "atum.phone-model-picker.v1."

    public struct AgentScope: Equatable, Sendable {
        public let accountID: String
        public let roomID: String
        public let principal: String

        public init(accountID: String, roomID: String, principal: String) {
            self.accountID = accountID
            self.roomID = roomID
            self.principal = principal
        }

        fileprivate var roomAgentKey: String? {
            guard [roomID, principal].allSatisfy(ModelPickerPreferences.validFavoriteID) else { return nil }
            return Data((roomID + "\u{0}" + principal).utf8).base64EncodedString()
        }
    }

    /// Presentation only. The live reads still decide the route and write fences.
    public struct ResolvedModel: Codable, Equatable, Sendable {
        public let model: String
        public let name: String

        public init(model: String, name: String) {
            self.model = model
            self.name = name
        }
    }

    private let defaults: UserDefaults
    private let modelKeyPrefix: String

    public init(defaults: UserDefaults = .standard, resolvedModelKeyPrefix: String = "") {
        self.defaults = defaults
        modelKeyPrefix = resolvedModelKeyPrefix + "atum.phone-model-picker.resolved.v1."
    }

    public func read(matrixAccountID: String, destinationID: String) -> ModelPickerPreferences {
        guard let key = Self.key(matrixAccountID: matrixAccountID, destinationID: destinationID),
              let data = defaults.data(forKey: key), data.count <= Self.maximumBytes,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(root.keys) == ["version", "favorites"],
              root["version"] as? Int == Self.version,
              let values = root["favorites"] as? [String],
              values.count <= ModelPickerPreferences.maximumFavorites,
              Set(values).count == values.count,
              values.allSatisfy(ModelPickerPreferences.validFavoriteID) else {
            return ModelPickerPreferences()
        }
        return ModelPickerPreferences(favorites: values)
    }

    public func write(_ preferences: ModelPickerPreferences,
                      matrixAccountID: String,
                      destinationID: String) {
        guard let key = Self.key(matrixAccountID: matrixAccountID, destinationID: destinationID),
              let data = try? JSONSerialization.data(withJSONObject: [
                  "version": Self.version,
                  "favorites": preferences.favorites
              ], options: [.sortedKeys]),
              data.count <= Self.maximumBytes else { return }
        defaults.set(data, forKey: key)
    }

    public func resolvedModel(for scope: AgentScope) -> ResolvedModel? {
        guard let account = modelKey(accountID: scope.accountID), let key = scope.roomAgentKey,
              let data = defaults.dictionary(forKey: account)?[key] as? Data, data.count <= 8_192,
              let model = try? JSONDecoder().decode(ResolvedModel.self, from: data),
              Self.valid(model) else { return nil }
        return model
    }

    public func remember(_ model: ResolvedModel, for scope: AgentScope) {
        guard let account = modelKey(accountID: scope.accountID), let key = scope.roomAgentKey,
              Self.valid(model), let data = try? JSONEncoder().encode(model) else { return }
        var models = defaults.dictionary(forKey: account) ?? [:]
        if let existing = models[key] as? Data,
           (try? JSONDecoder().decode(ResolvedModel.self, from: existing)) == model { return }
        models[key] = data
        defaults.set(models, forKey: account)
    }

    /// A contextless sign-out has no reliable account ID to target.
    public func clearResolvedModels(accountID: String?) {
        if let accountID {
            if let key = modelKey(accountID: accountID) { defaults.removeObject(forKey: key) }
        } else {
            for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(modelKeyPrefix) {
                defaults.removeObject(forKey: key)
            }
        }
    }

    private func modelKey(accountID: String) -> String? {
        guard Self.validMatrixAccountID(accountID) else { return nil }
        return modelKeyPrefix + Data(accountID.utf8).base64EncodedString()
    }

    private static func valid(_ model: ResolvedModel) -> Bool {
        ModelPickerPreferences.validFavoriteID(model.model) && ModelPickerPreferences.validFavoriteID(model.name)
    }

    private static func key(matrixAccountID: String, destinationID: String) -> String? {
        guard validMatrixAccountID(matrixAccountID), validDestinationID(destinationID) else { return nil }
        let scope = matrixAccountID + "\u{0}" + destinationID
        let encoded = Data(scope.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "")
        return keyPrefix + encoded
    }

    private static func validMatrixAccountID(_ value: String) -> Bool {
        value.first == "@" && value.count <= 1_024
            && value.unicodeScalars.allSatisfy {
                !CharacterSet.controlCharacters.contains($0) && !CharacterSet.whitespacesAndNewlines.contains($0)
            }
    }

    private static func validDestinationID(_ value: String) -> Bool {
        if value == "cloud" { return true }
        return value.range(of: #"\Amac:[A-Za-z0-9_-]{1,128}\z"#,
                           options: .regularExpression) != nil
    }
}
