import Foundation

/// Reads the committed desktop String Catalog. The UI never owns translations.
public struct AtumCopy {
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

    private struct Unit: Decodable { let value: String }
    private struct Variant: Decodable { let stringUnit: Unit }
    private struct Variations: Decodable { let plural: [String: Variant] }
    private struct Substitution: Decodable { let argNum: Int; let variations: Variations }
    private struct Localization: Decodable {
        let stringUnit: Unit
        let substitutions: [String: Substitution]?
    }
    private struct Entry: Decodable { let localizations: [String: Localization] }
    private struct Catalog: Decodable { let sourceLanguage: String; let strings: [String: Entry] }
    /// `choice`: one of `values`, already folded into the key (`….plan=codex`);
    /// it is checked, never formatted into the text.
    private struct Parameter: Decodable { let kind: String; let nullable: Bool; let values: [String]? }
    private struct Exact: Decodable {
        let argumentIndex: Int
        let value: Int64
        let key: String
        let alternatives: [Exact]?
    }
    private struct Contract: Decodable {
        let schemaVersion: Int
        let parameters: [String: [Parameter]]
        let exactValues: [String: Exact]
        let arrayLengths: [String: [String: Int]]
    }

    private enum Tables {
        case source(Catalog)
        case compiled(NativeTables)
    }

    private struct NativeTables {
        let languages: [String: Bundle]
        let primaryLocale: String
        let primaryStrings: [String: String]

        func string(_ key: String, locale: String) -> String? {
            if locale == primaryLocale { return primaryStrings[key] }
            guard let bundle = languages[locale] else { return nil }
            return Self.lookup(key, in: bundle)
        }

        static func lookup(_ key: String, in bundle: Bundle) -> String? {
            let missing = "__atum_missing_localization__"
            let value = bundle.localizedString(forKey: key, value: missing, table: "Localizable")
            guard value == missing else { return value }
            // A translation is allowed to equal the missing-value marker.
            return bundle.localizedString(forKey: key, value: missing + "?", table: "Localizable") == value ? value : nil
        }
    }

    private let tables: Tables
    private let contract: Contract
    public let locales: Set<String>

    public init() throws {
        try self.init(catalogData: AtumDesign.data(for: "Localizable.xcstrings"),
                      contractData: AtumDesign.data(for: "copy-contract.json"),
                      locales: Set(AtumDesign.manifest().locales))
    }

    public init(catalogData: Data, contractData: Data, locales: Set<String>) throws {
        let catalog = try JSONDecoder().decode(Catalog.self, from: catalogData)
        tables = .source(catalog)
        contract = try Self.decodeContract(contractData)
        self.locales = locales
    }

    /// Load Xcode's compiled tables for a pinned export. Keep the current language's literal
    /// strings ready; Foundation resolves plurals and every other supported language on demand.
    public init(compiledTablesAt directory: URL, contractData: Data, locales: Set<String>,
                primaryLocale: String) throws {
        let languages = try Dictionary(uniqueKeysWithValues: locales.map { locale in
            guard !locale.isEmpty, !locale.contains("/"), !locale.contains("\\"),
                  let bundle = Bundle(url: directory.appendingPathComponent(locale + ".lproj")) else {
                throw CopyError.unsupportedLocale(locale)
            }
            return (locale, bundle)
        })
        guard let primary = languages[primaryLocale] else { throw CopyError.unsupportedLocale(primaryLocale) }
        guard let file = primary.url(forResource: "Localizable", withExtension: "strings") else {
            throw AtumDesign.ResourceError.missingResource("Localizable.strings")
        }
        contract = try Self.decodeContract(contractData)
        var values = try PropertyListDecoder().decode([String: String].self, from: Data(contentsOf: file))
        // Keep the system's localized format strings, including their plural metadata.
        if let rules = primary.url(forResource: "Localizable", withExtension: "stringsdict") {
            guard let entries = try PropertyListSerialization.propertyList(from: Data(contentsOf: rules),
                                                                          format: nil) as? [String: Any] else {
                throw CopyError.invalidFormat("Localizable.stringsdict")
            }
            for key in entries.keys {
                guard let format = NativeTables.lookup(key, in: primary) else { throw CopyError.missingKey(key) }
                values[key] = format
            }
        }
        // Let the app select the source catalog before it starts using a stale or incomplete table.
        if let missing = contract.parameters.keys.first(where: { values[$0] == nil }) {
            throw CopyError.missingKey(missing)
        }
        tables = .compiled(NativeTables(languages: languages, primaryLocale: primaryLocale, primaryStrings: values))
        self.locales = locales
    }

    private static func decodeContract(_ data: Data) throws -> Contract {
        let contract = try JSONDecoder().decode(Contract.self, from: data)
        guard contract.schemaVersion == AtumDesign.supportedSchemaVersion else {
            throw AtumDesign.ResourceError.unsupportedSchema(contract.schemaVersion)
        }
        return contract
    }

    public func contains(_ key: String) -> Bool {
        switch tables {
        case let .source(catalog): catalog.strings[key] != nil
        case let .compiled(native): native.string(key, locale: native.primaryLocale) != nil
        }
    }

    /// The argument kinds (`"string"` or `"number"`) the export declares for a
    /// key, in order, or nil when the key has no contract entry.
    public func parameterKinds(_ key: String) -> [String]? { contract.parameters[key]?.map(\.kind) }

    public func text(_ key: String, locale: String, arguments: [Argument] = []) throws -> String {
        guard locales.contains(locale) else { throw CopyError.unsupportedLocale(locale) }
        guard let parameters = contract.parameters[key] else { throw CopyError.missingKey(key) }
        if case let .source(catalog) = tables, catalog.strings[key] == nil {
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
        if let exact = contract.exactValues[key] {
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
        let literal = parameters.allSatisfy { $0.kind == "choice" }
        var format: String
        var formatLocale: Locale?
        switch tables {
        case let .compiled(native):
            guard let value = native.string(selected, locale: locale) else { throw CopyError.missingKey(selected) }
            if literal { return value }
            format = value
            // English CLDR treats -1 as singular. Desktop uses "one" only for positive 1.
            // The pinned plural keys each have a single numeric selector. The root locale
            // selects "other" here while the format string stays in the requested language.
            if locale == "en", arguments.contains(.number(-1)),
               parameters.filter({ $0.kind == "number" }).count == 1 {
                formatLocale = Locale(identifier: "und")
            }
        case let .source(catalog):
            guard let localization = catalog.strings[selected]?.localizations[locale] else {
                throw CopyError.missingKey(selected)
            }
            // Plain source strings are literal, even when they contain '%' or '%@'.
            // A choice argument is in the key, not the text, so a key whose only
            // arguments are choices is plain too.
            if literal { return localization.stringUnit.value }
            format = localization.stringUnit.value
            for (name, substitution) in localization.substitutions ?? [:] {
                guard arguments.indices.contains(substitution.argNum - 1),
                      case let .number(count) = arguments[substitution.argNum - 1] else {
                    throw CopyError.invalidArguments(key)
                }
                // The producer emits one/other only and explicit exact-value branches.
                // CLDR ja/zh/vi have no 'one'; exact branches preserve source count=1.
                let category = count == 1 && locale == "en" ? "one" : "other"
                guard let variation = substitution.variations.plural[category] else {
                    throw CopyError.invalidFormat(key)
                }
                format = format.replacingOccurrences(of: "%#@\(name)@", with: variation.stringUnit.value)
            }
            guard !format.contains("%#@") else { throw CopyError.invalidFormat(key) }
        }
        let values: [CVarArg] = arguments.map { argument in
            switch argument {
            case let .text(value): return value as NSString
            case let .number(value): return value
            }
        }
        // The source interpolates plain numbers; do not add locale grouping.
        return String(format: format, locale: formatLocale, arguments: values)
    }

    public func arrayLength(_ key: String, locale: String) throws -> Int {
        guard locales.contains(locale) else { throw CopyError.unsupportedLocale(locale) }
        guard let length = contract.arrayLengths[locale]?[key] else { throw CopyError.missingKey(key) }
        return length
    }
}
