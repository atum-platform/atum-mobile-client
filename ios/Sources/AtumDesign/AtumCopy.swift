import Foundation
import os

/// Reads the committed desktop String Catalog. The UI never owns translations.
public struct AtumCopy: Sendable {
    public enum Argument: Equatable, Sendable {
        case text(String)
        case number(Int64)
    }

    public enum CopyError: Error, Equatable {
        case unsupportedLocale(String)
        case missingKey(String)
        case invalidArguments(String)
        case invalidFormat(String)
    }

    private struct Substitution: Sendable {
        let argNum: Int
        let plural: [String: String]
    }
    private struct Localization: Sendable {
        let value: String
        let substitutions: [String: Substitution]?
    }
    /// `choice`: one of `values`, already folded into the key (`….plan=codex`);
    /// it is checked, never formatted into the text.
    private struct Parameter: Sendable {
        let kind: String
        let nullable: Bool
        let values: [String]?
    }
    private struct Exact: Sendable {
        let argumentIndex: Int
        let value: Int64
        let key: String
        let alternatives: [Exact]?
    }
    private struct Contract: Sendable {
        let schemaVersion: Int
        let parameters: [String: [Parameter]]
        let exactValues: [String: Exact]
        let arrayLengths: [String: [String: Int]]
    }

    /// Thread-safe, per-locale lazy catalog storage. Cold launch decodes only
    /// the requested locale (+ `"en"` fallback) via `JSONSerialization` inside
    /// an `autoreleasepool` and drops the raw JSON object immediately; any other
    /// locale requested later is loaded on demand and cached once.
    private final class Storage: Sendable {
        struct TableState: Sendable {
            var tables: [String: [String: Localization]]
            var loadedLocales: Set<String>
        }

        let locales: Set<String>
        let knownKeys: Set<String>
        let contract: Contract
        private let catalogLoader: @Sendable () throws -> Data
        private let state: OSAllocatedUnfairLock<TableState>

        init(catalogLoader: @escaping @Sendable () throws -> Data,
             contractData: Data,
             locales: Set<String>,
             initialLocales: Set<String>) throws {
            let contract = try Self.parseContract(contractData)
            guard contract.schemaVersion == AtumDesign.supportedSchemaVersion else {
                throw AtumDesign.ResourceError.unsupportedSchema(contract.schemaVersion)
            }
            let targets = initialLocales.intersection(locales)
            let (keys, tables) = try Self.parseCatalog(catalogLoader(), locales: targets)
            self.locales = locales
            self.knownKeys = keys
            self.contract = contract
            self.catalogLoader = catalogLoader
            self.state = OSAllocatedUnfairLock(initialState: TableState(tables: tables, loadedLocales: targets))
        }

        var loadedLocales: Set<String> {
            state.withLock { $0.loadedLocales }
        }

        func localization(forKey key: String, locale: String) throws -> Localization? {
            if let existing = state.withLock({ state -> Localization?? in
                guard state.loadedLocales.contains(locale) else { return nil }
                return .some(state.tables[locale]?[key])
            }) {
                return existing
            }
            let (_, parsed) = try Self.parseCatalog(catalogLoader(), locales: [locale])
            return state.withLock { state in
                if !state.loadedLocales.contains(locale) {
                    state.tables[locale] = parsed[locale] ?? [:]
                    state.loadedLocales.insert(locale)
                }
                return state.tables[locale]?[key]
            }
        }

        private static func parseCatalog(_ data: Data, locales targetLocales: Set<String>) throws
            -> (Set<String>, [String: [String: Localization]]) {
            try autoreleasepool {
                let raw = try JSONSerialization.jsonObject(with: data)
                guard let root = raw as? [String: Any],
                      root["sourceLanguage"] is String,
                      let strings = root["strings"] as? [String: Any] else {
                    throw Self.corrupted("Invalid Localizable.xcstrings root")
                }
                var knownKeys = Set<String>()
                knownKeys.reserveCapacity(strings.count)
                var tables: [String: [String: Localization]] = [:]
                for locale in targetLocales {
                    var table: [String: Localization] = [:]
                    table.reserveCapacity(strings.count)
                    tables[locale] = table
                }
                for (key, rawEntry) in strings {
                    knownKeys.insert(key)
                    guard let entry = rawEntry as? [String: Any],
                          let localizations = entry["localizations"] as? [String: Any] else {
                        throw Self.corrupted("Invalid catalog entry for key \(key)")
                    }
                    for locale in targetLocales {
                        guard let rawLoc = localizations[locale] else { continue }
                        tables[locale]?[key] = try parseLocalization(rawLoc, key: key, locale: locale)
                    }
                }
                return (knownKeys, tables)
            }
        }

        private static func parseLocalization(_ raw: Any, key: String, locale: String) throws -> Localization {
            guard let dict = raw as? [String: Any],
                  let unit = dict["stringUnit"] as? [String: Any],
                  let value = unit["value"] as? String else {
                throw Self.corrupted("Invalid localization for \(key) [\(locale)]")
            }
            var parsedSubstitutions: [String: Substitution]?
            if let rawSubs = dict["substitutions"], !(rawSubs is NSNull) {
                guard let subsDict = rawSubs as? [String: Any] else {
                    throw Self.corrupted("Invalid substitutions for \(key) [\(locale)]")
                }
                var subs: [String: Substitution] = [:]
                subs.reserveCapacity(subsDict.count)
                for (name, rawSub) in subsDict {
                    guard let subDict = rawSub as? [String: Any],
                          let argNum = intValue(subDict["argNum"]),
                          let variations = subDict["variations"] as? [String: Any],
                          let rawPlural = variations["plural"] as? [String: Any] else {
                        throw Self.corrupted("Invalid substitution \(name) for \(key) [\(locale)]")
                    }
                    var plural: [String: String] = [:]
                    plural.reserveCapacity(rawPlural.count)
                    for (category, rawVariant) in rawPlural {
                        guard let variantDict = rawVariant as? [String: Any],
                              let variantUnit = variantDict["stringUnit"] as? [String: Any],
                              let variantValue = variantUnit["value"] as? String else {
                            throw Self.corrupted("Invalid plural variant \(category) for \(key) [\(locale)]")
                        }
                        plural[category] = variantValue
                    }
                    subs[name] = Substitution(argNum: argNum, plural: plural)
                }
                parsedSubstitutions = subs
            }
            return Localization(value: value, substitutions: parsedSubstitutions)
        }

        private static func parseContract(_ data: Data) throws -> Contract {
            try autoreleasepool {
                let raw = try JSONSerialization.jsonObject(with: data)
                guard let root = raw as? [String: Any],
                      let schemaVersion = intValue(root["schemaVersion"]),
                      let rawParams = root["parameters"] as? [String: Any],
                      let rawExact = root["exactValues"] as? [String: Any],
                      let rawLengths = root["arrayLengths"] as? [String: Any] else {
                    throw Self.corrupted("Invalid copy-contract.json root")
                }
                var parameters: [String: [Parameter]] = [:]
                parameters.reserveCapacity(rawParams.count)
                for (key, value) in rawParams {
                    guard let list = value as? [[String: Any]] else {
                        throw Self.corrupted("Invalid parameters for \(key)")
                    }
                    parameters[key] = try list.map { item in
                        guard let kind = item["kind"] as? String,
                              let nullable = boolValue(item["nullable"]) else {
                            throw Self.corrupted("Invalid parameter entry for \(key)")
                        }
                        let values: [String]?
                        if let rawValues = item["values"], !(rawValues is NSNull) {
                            guard let parsed = rawValues as? [String] else {
                                throw Self.corrupted("Invalid choice values for \(key)")
                            }
                            values = parsed
                        } else {
                            values = nil
                        }
                        return Parameter(kind: kind, nullable: nullable, values: values)
                    }
                }
                var exactValues: [String: Exact] = [:]
                exactValues.reserveCapacity(rawExact.count)
                for (key, value) in rawExact {
                    guard let dict = value as? [String: Any] else {
                        throw Self.corrupted("Invalid exact value for \(key)")
                    }
                    exactValues[key] = try parseExact(dict)
                }
                var arrayLengths: [String: [String: Int]] = [:]
                arrayLengths.reserveCapacity(rawLengths.count)
                for (locale, value) in rawLengths {
                    guard let map = value as? [String: Any] else {
                        throw Self.corrupted("Invalid arrayLengths for \(locale)")
                    }
                    var inner: [String: Int] = [:]
                    inner.reserveCapacity(map.count)
                    for (entryKey, count) in map {
                        guard let parsed = intValue(count) else {
                            throw Self.corrupted("Invalid arrayLength for \(locale).\(entryKey)")
                        }
                        inner[entryKey] = parsed
                    }
                    arrayLengths[locale] = inner
                }
                return Contract(schemaVersion: schemaVersion,
                                parameters: parameters,
                                exactValues: exactValues,
                                arrayLengths: arrayLengths)
            }
        }

        private static func parseExact(_ dict: [String: Any]) throws -> Exact {
            guard let argumentIndex = intValue(dict["argumentIndex"]),
                  let value = int64Value(dict["value"]),
                  let key = dict["key"] as? String else {
                throw Self.corrupted("Invalid exact branch")
            }
            let alternatives: [Exact]?
            if let rawAlts = dict["alternatives"], !(rawAlts is NSNull) {
                guard let list = rawAlts as? [[String: Any]] else {
                    throw Self.corrupted("Invalid exact alternatives")
                }
                alternatives = try list.map(parseExact)
            } else {
                alternatives = nil
            }
            return Exact(argumentIndex: argumentIndex, value: value, key: key, alternatives: alternatives)
        }

        private static func boolValue(_ raw: Any?) -> Bool? {
            guard let number = raw as? NSNumber,
                  CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
            return number.boolValue
        }

        private static func intValue(_ raw: Any?) -> Int? {
            guard let number = raw as? NSNumber,
                  CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            return number.intValue
        }

        private static func int64Value(_ raw: Any?) -> Int64? {
            guard let number = raw as? NSNumber,
                  CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            return number.int64Value
        }

        private static func corrupted(_ description: String) -> DecodingError {
            DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: description))
        }
    }

    private static let vendoredCache = OSAllocatedUnfairLock<Storage?>(initialState: nil)

    private let storage: Storage
    public let locales: Set<String>

    public init() throws {
        let manifestLocales = Set(try AtumDesign.manifest().locales)
        storage = try Self.sharedVendoredStorage(locales: manifestLocales, initialLocales: manifestLocales)
        locales = storage.locales
    }

    /// Cold-launch fast path: decodes only `preferredLocale` (+ `"en"` fallback)
    /// into the shared vendored table; any other locale loads lazily on demand.
    public init(preferredLocale: String) throws {
        let manifestLocales = Set(try AtumDesign.manifest().locales)
        let requested = Set([preferredLocale, "en"]).intersection(manifestLocales)
        let initial = requested.isEmpty ? manifestLocales : requested
        storage = try Self.sharedVendoredStorage(locales: manifestLocales, initialLocales: initial)
        locales = storage.locales
    }

    public init(catalogData: Data, contractData: Data, locales: Set<String>) throws {
        try self.init(catalogData: catalogData, contractData: contractData,
                      locales: locales, preferredLocales: nil)
    }

    public init(catalogData: Data, contractData: Data, locales: Set<String>,
                preferredLocales: Set<String>?) throws {
        let initial = preferredLocales ?? locales
        storage = try Storage(catalogLoader: { catalogData },
                              contractData: contractData,
                              locales: locales,
                              initialLocales: initial)
        self.locales = locales
    }

    private static func sharedVendoredStorage(locales: Set<String>,
                                              initialLocales: Set<String>) throws -> Storage {
        if let cached = vendoredCache.withLock({ $0 }) {
            return cached
        }
        let created = try Storage(
            catalogLoader: { try AtumDesign.data(for: "Localizable.xcstrings") },
            contractData: try AtumDesign.data(for: "copy-contract.json"),
            locales: locales,
            initialLocales: initialLocales
        )
        return vendoredCache.withLock { cached in
            if let existing = cached { return existing }
            cached = created
            return created
        }
    }

    package var loadedLocales: Set<String> { storage.loadedLocales }

    public func contains(_ key: String) -> Bool { storage.knownKeys.contains(key) }

    /// The argument kinds (`"string"` or `"number"`) the export declares for a
    /// key, in order, or nil when the key has no contract entry.
    public func parameterKinds(_ key: String) -> [String]? { storage.contract.parameters[key]?.map(\.kind) }

    public func text(_ key: String, locale: String, arguments: [Argument] = []) throws -> String {
        guard locales.contains(locale) else { throw CopyError.unsupportedLocale(locale) }
        guard storage.knownKeys.contains(key), let parameters = storage.contract.parameters[key] else {
            throw CopyError.missingKey(key)
        }
        guard parameters.count == arguments.count else { throw CopyError.invalidArguments(key) }
        for (parameter, argument) in zip(parameters, arguments) {
            switch (parameter.kind, argument) {
            case ("string", .text), ("number", .number): break
            // The value must be the one the key was exported for.
            case let ("choice", .text(value)) where parameter.values?.contains(value) == true
                && (key.hasSuffix("=" + value) || key.contains("=" + value + ".")): break
            default: throw CopyError.invalidArguments(key)
            }
        }
        var selected = key
        if let exact = storage.contract.exactValues[key] {
            for branch in [exact] + (exact.alternatives ?? []) {
                guard arguments.indices.contains(branch.argumentIndex - 1) else {
                    throw CopyError.invalidArguments(key)
                }
                if arguments[branch.argumentIndex - 1] == .number(branch.value) {
                    selected = branch.key
                    break
                }
            }
        }
        guard let localization = try storage.localization(forKey: selected, locale: locale) else {
            throw CopyError.missingKey(selected)
        }
        // Plain source strings are literal, even when they contain '%' or '%@'.
        // A choice argument is in the key, not the text, so a key whose only
        // arguments are choices is plain too.
        guard parameters.contains(where: { $0.kind != "choice" }) else { return localization.value }
        var format = localization.value
        for (name, substitution) in localization.substitutions ?? [:] {
            guard arguments.indices.contains(substitution.argNum - 1),
                  case let .number(count) = arguments[substitution.argNum - 1] else {
                throw CopyError.invalidArguments(key)
            }
            // The producer emits one/other only and explicit exact-value branches.
            // CLDR ja/zh/vi have no 'one'; exact branches preserve source count=1.
            let category = count == 1 && locale == "en" ? "one" : "other"
            guard let variation = substitution.plural[category] else {
                throw CopyError.invalidFormat(key)
            }
            format = format.replacingOccurrences(of: "%#@\(name)@", with: variation)
        }
        guard !format.contains("%#@") else { throw CopyError.invalidFormat(key) }
        let values: [CVarArg] = arguments.map { argument in
            switch argument {
            case let .text(value): return value as NSString
            case let .number(value): return value
            }
        }
        // The source interpolates plain numbers; do not add locale grouping.
        return String(format: format, arguments: values)
    }

    public func arrayLength(_ key: String, locale: String) throws -> Int {
        guard locales.contains(locale) else { throw CopyError.unsupportedLocale(locale) }
        guard let length = storage.contract.arrayLengths[locale]?[key] else { throw CopyError.missingKey(key) }
        return length
    }
}
