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

    private struct Substitution: Equatable, Sendable {
        let argNum: Int
        let plural: [String: String]
    }
    private struct Localization: Equatable, Sendable {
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

    /// Thread-safe, per-locale lazy catalog storage backed by a zero-copy UTF-8
    /// scanner over memory-mapped `Localizable.xcstrings` and a compact on-disk
    /// per-locale binary cache for vendored bundles.
    ///
    /// Cold launch decodes only the active locale (never all 5 locales and never
    /// `JSONSerialization` Obj-C object graphs), and defers `copy-contract.json`
    /// parsing on the vendored path until parameter metadata or validation is needed.
    private final class Storage: Sendable {
        struct TableState: Sendable {
            var tables: [String: [String: Localization]]
            var loadedLocales: Set<String>
            var contract: Contract?
        }

        let locales: Set<String>
        let knownKeys: Set<String>
        private let cacheKey: String?
        private let catalogLoader: @Sendable () throws -> Data
        private let contractLoader: (@Sendable () throws -> Data)?
        private let state: OSAllocatedUnfairLock<TableState>

        init(catalogLoader: @escaping @Sendable () throws -> Data,
             contractData: Data?,
             contractLoader: (@Sendable () throws -> Data)?,
             locales: Set<String>,
             initialLocales: Set<String>,
             cacheKey: String?) throws {
            let eagerContract: Contract?
            if let contractData {
                let parsed = try Self.parseContract(contractData)
                guard parsed.schemaVersion == AtumDesign.supportedSchemaVersion else {
                    throw AtumDesign.ResourceError.unsupportedSchema(parsed.schemaVersion)
                }
                eagerContract = parsed
            } else {
                eagerContract = nil
            }

            let targets = initialLocales.intersection(locales)
            let keys: Set<String>
            let tables: [String: [String: Localization]]

            if let cacheKey, targets.count == 1, let singleLocale = targets.first,
               let cached = BinaryLocaleCache.read(cacheKey: cacheKey, locale: singleLocale) {
                keys = cached.knownKeys
                tables = [singleLocale: cached.table]
            } else {
                let parsed = try Self.parseCatalog(catalogLoader(), locales: targets)
                keys = parsed.0
                tables = parsed.1
                if let cacheKey {
                    for locale in targets {
                        if let table = tables[locale] {
                            BinaryLocaleCache.writeAsync(cacheKey: cacheKey, locale: locale,
                                                         knownKeys: keys, table: table)
                        }
                    }
                }
            }

            self.locales = locales
            self.knownKeys = keys
            self.cacheKey = cacheKey
            self.catalogLoader = catalogLoader
            self.contractLoader = contractLoader
            self.state = OSAllocatedUnfairLock(initialState: TableState(
                tables: tables, loadedLocales: targets, contract: eagerContract
            ))
        }

        var loadedLocales: Set<String> {
            state.withLock { $0.loadedLocales }
        }

        func resolvedContract() throws -> Contract {
            if let existing = state.withLock({ $0.contract }) {
                return existing
            }
            guard let contractLoader else {
                throw Self.corrupted("Missing copy-contract.json loader")
            }
            let parsed = try Self.parseContract(contractLoader())
            guard parsed.schemaVersion == AtumDesign.supportedSchemaVersion else {
                throw AtumDesign.ResourceError.unsupportedSchema(parsed.schemaVersion)
            }
            return state.withLock { state in
                if let existing = state.contract { return existing }
                state.contract = parsed
                return parsed
            }
        }

        func localization(forKey key: String, locale: String) throws -> Localization? {
            if let existing = state.withLock({ state -> Localization?? in
                guard state.loadedLocales.contains(locale) else { return nil }
                return .some(state.tables[locale]?[key])
            }) {
                return existing
            }

            let loadedTable: [String: Localization]
            if let cacheKey, let cached = BinaryLocaleCache.read(cacheKey: cacheKey, locale: locale) {
                loadedTable = cached.table
            } else {
                let (keys, parsed) = try Self.parseCatalog(catalogLoader(), locales: [locale])
                loadedTable = parsed[locale] ?? [:]
                if let cacheKey {
                    BinaryLocaleCache.writeAsync(cacheKey: cacheKey, locale: locale,
                                                 knownKeys: keys, table: loadedTable)
                }
            }

            return state.withLock { state in
                if !state.loadedLocales.contains(locale) {
                    state.tables[locale] = loadedTable
                    state.loadedLocales.insert(locale)
                }
                return state.tables[locale]?[key]
            }
        }

        static func parseCatalog(_ data: Data, locales targetLocales: Set<String>) throws
            -> (Set<String>, [String: [String: Localization]]) {
            try data.withUnsafeBytes { rawBuffer in
                let bytes = rawBuffer.bindMemory(to: UInt8.self)
                var reader = FastJSONReader(bytes: bytes)
                try reader.expectByte(0x7B) // '{'

                let localeTargets: [(locale: String, utf8: [UInt8])] = targetLocales.map { ($0, Array($0.utf8)) }
                var hasSourceLanguage = false
                var hasStrings = false
                var knownKeys = Set<String>()
                var tables: [String: [String: Localization]] = [:]
                for locale in targetLocales {
                    var table: [String: Localization] = [:]
                    table.reserveCapacity(2_600)
                    tables[locale] = table
                }

                reader.skipWhitespace()
                if reader.peek() != 0x7D { // '}'
                    while true {
                        let topKey = try reader.readKeySlice()
                        try reader.expectByte(0x3A) // ':'
                        if reader.sliceEquals(topKey, Self.sourceLanguageBytes) {
                            _ = try reader.readString()
                            hasSourceLanguage = true
                        } else if reader.sliceEquals(topKey, Self.stringsBytes) {
                            hasStrings = true
                            try parseStringsObject(&reader, localeTargets: localeTargets,
                                                   knownKeys: &knownKeys, tables: &tables)
                        } else {
                            try reader.skipValue()
                        }
                        reader.skipWhitespace()
                        if reader.consumeIf(0x2C) { continue } // ','
                        break
                    }
                }
                try reader.expectByte(0x7D) // '}'
                reader.skipWhitespace()
                guard reader.isAtEnd, hasSourceLanguage, hasStrings else {
                    throw Self.corrupted("Invalid Localizable.xcstrings root")
                }
                return (knownKeys, tables)
            }
        }

        private static func parseStringsObject(
            _ reader: inout FastJSONReader,
            localeTargets: [(locale: String, utf8: [UInt8])],
            knownKeys: inout Set<String>,
            tables: inout [String: [String: Localization]]
        ) throws {
            try reader.expectByte(0x7B) // '{'
            knownKeys.reserveCapacity(2_600)
            reader.skipWhitespace()
            if reader.peek() != 0x7D {
                while true {
                    let key = try reader.readString()
                    knownKeys.insert(key)
                    try reader.expectByte(0x3A) // ':'
                    try parseStringEntry(&reader, key: key, localeTargets: localeTargets, tables: &tables)
                    reader.skipWhitespace()
                    if reader.consumeIf(0x2C) { continue }
                    break
                }
            }
            try reader.expectByte(0x7D) // '}'
        }

        private static func parseStringEntry(
            _ reader: inout FastJSONReader,
            key: String,
            localeTargets: [(locale: String, utf8: [UInt8])],
            tables: inout [String: [String: Localization]]
        ) throws {
            try reader.expectByte(0x7B) // '{'
            var foundLocalizations = false
            reader.skipWhitespace()
            if reader.peek() != 0x7D {
                while true {
                    let field = try reader.readKeySlice()
                    try reader.expectByte(0x3A) // ':'
                    if reader.sliceEquals(field, Self.localizationsBytes) {
                        foundLocalizations = true
                        if localeTargets.isEmpty {
                            try reader.skipObject()
                        } else {
                            try parseLocalizationsObject(&reader, key: key, localeTargets: localeTargets, tables: &tables)
                        }
                    } else {
                        try reader.skipValue()
                    }
                    reader.skipWhitespace()
                    if reader.consumeIf(0x2C) { continue }
                    break
                }
            }
            try reader.expectByte(0x7D) // '}'
            guard foundLocalizations else {
                throw Self.corrupted("Invalid catalog entry for key \(key)")
            }
        }

        private static func parseLocalizationsObject(
            _ reader: inout FastJSONReader,
            key: String,
            localeTargets: [(locale: String, utf8: [UInt8])],
            tables: inout [String: [String: Localization]]
        ) throws {
            try reader.expectByte(0x7B) // '{'
            reader.skipWhitespace()
            if reader.peek() != 0x7D {
                while true {
                    let localeSlice = try reader.readKeySlice()
                    try reader.expectByte(0x3A) // ':'
                    var matchedLocale: String?
                    for target in localeTargets where reader.sliceEquals(localeSlice, target.utf8) {
                        matchedLocale = target.locale
                        break
                    }
                    if let locale = matchedLocale {
                        tables[locale]?[key] = try parseLocalizationObject(&reader, key: key, locale: locale)
                    } else {
                        try reader.skipValue()
                    }
                    reader.skipWhitespace()
                    if reader.consumeIf(0x2C) { continue }
                    break
                }
            }
            try reader.expectByte(0x7D) // '}'
        }

        private static func parseLocalizationObject(
            _ reader: inout FastJSONReader, key: String, locale: String
        ) throws -> Localization {
            try reader.expectByte(0x7B) // '{'
            var unitValue: String?
            var substitutions: [String: Substitution]?
            reader.skipWhitespace()
            if reader.peek() != 0x7D {
                while true {
                    let field = try reader.readKeySlice()
                    try reader.expectByte(0x3A) // ':'
                    if reader.sliceEquals(field, Self.stringUnitBytes) {
                        unitValue = try parseStringUnitValue(&reader, key: key, locale: locale)
                    } else if reader.sliceEquals(field, Self.substitutionsBytes) {
                        reader.skipWhitespace()
                        if reader.consumeNullIfPresent() {
                            substitutions = nil
                        } else {
                            substitutions = try parseSubstitutionsObject(&reader, key: key, locale: locale)
                        }
                    } else {
                        try reader.skipValue()
                    }
                    reader.skipWhitespace()
                    if reader.consumeIf(0x2C) { continue }
                    break
                }
            }
            try reader.expectByte(0x7D) // '}'
            guard let value = unitValue else {
                throw Self.corrupted("Invalid localization for \(key) [\(locale)]")
            }
            return Localization(value: value, substitutions: substitutions)
        }

        private static func parseStringUnitValue(
            _ reader: inout FastJSONReader, key: String, locale: String
        ) throws -> String {
            try reader.expectByte(0x7B) // '{'
            var value: String?
            reader.skipWhitespace()
            if reader.peek() != 0x7D {
                while true {
                    let field = try reader.readKeySlice()
                    try reader.expectByte(0x3A) // ':'
                    if reader.sliceEquals(field, Self.valueBytes) {
                        value = try reader.readString()
                    } else {
                        try reader.skipValue()
                    }
                    reader.skipWhitespace()
                    if reader.consumeIf(0x2C) { continue }
                    break
                }
            }
            try reader.expectByte(0x7D) // '}'
            guard let value else {
                throw Self.corrupted("Invalid stringUnit for \(key) [\(locale)]")
            }
            return value
        }

        private static func parseSubstitutionsObject(
            _ reader: inout FastJSONReader, key: String, locale: String
        ) throws -> [String: Substitution] {
            try reader.expectByte(0x7B) // '{'
            var result: [String: Substitution] = [:]
            reader.skipWhitespace()
            if reader.peek() != 0x7D {
                while true {
                    let name = try reader.readString()
                    try reader.expectByte(0x3A) // ':'
                    result[name] = try parseSubstitutionEntry(&reader, key: key, locale: locale, name: name)
                    reader.skipWhitespace()
                    if reader.consumeIf(0x2C) { continue }
                    break
                }
            }
            try reader.expectByte(0x7D) // '}'
            return result
        }

        private static func parseSubstitutionEntry(
            _ reader: inout FastJSONReader, key: String, locale: String, name: String
        ) throws -> Substitution {
            try reader.expectByte(0x7B) // '{'
            var argNum: Int?
            var plural: [String: String]?
            reader.skipWhitespace()
            if reader.peek() != 0x7D {
                while true {
                    let field = try reader.readKeySlice()
                    try reader.expectByte(0x3A) // ':'
                    if reader.sliceEquals(field, Self.argNumBytes) {
                        argNum = Int(try reader.readInt64())
                    } else if reader.sliceEquals(field, Self.variationsBytes) {
                        plural = try parseVariationsPlural(&reader, key: key, locale: locale)
                    } else {
                        try reader.skipValue()
                    }
                    reader.skipWhitespace()
                    if reader.consumeIf(0x2C) { continue }
                    break
                }
            }
            try reader.expectByte(0x7D) // '}'
            guard let argNum, let plural else {
                throw Self.corrupted("Invalid substitution \(name) for \(key) [\(locale)]")
            }
            return Substitution(argNum: argNum, plural: plural)
        }

        private static func parseVariationsPlural(
            _ reader: inout FastJSONReader, key: String, locale: String
        ) throws -> [String: String] {
            try reader.expectByte(0x7B) // '{'
            var plural: [String: String]?
            reader.skipWhitespace()
            if reader.peek() != 0x7D {
                while true {
                    let field = try reader.readKeySlice()
                    try reader.expectByte(0x3A) // ':'
                    if reader.sliceEquals(field, Self.pluralBytes) {
                        plural = try parsePluralMap(&reader, key: key, locale: locale)
                    } else {
                        try reader.skipValue()
                    }
                    reader.skipWhitespace()
                    if reader.consumeIf(0x2C) { continue }
                    break
                }
            }
            try reader.expectByte(0x7D) // '}'
            guard let plural else {
                throw Self.corrupted("Invalid variations for \(key) [\(locale)]")
            }
            return plural
        }

        private static func parsePluralMap(
            _ reader: inout FastJSONReader, key: String, locale: String
        ) throws -> [String: String] {
            try reader.expectByte(0x7B) // '{'
            var result: [String: String] = [:]
            reader.skipWhitespace()
            if reader.peek() != 0x7D {
                while true {
                    let category = try reader.readString()
                    try reader.expectByte(0x3A) // ':'
                    try reader.expectByte(0x7B) // '{'
                    var variantValue: String?
                    reader.skipWhitespace()
                    if reader.peek() != 0x7D {
                        while true {
                            let field = try reader.readKeySlice()
                            try reader.expectByte(0x3A) // ':'
                            if reader.sliceEquals(field, Self.stringUnitBytes) {
                                variantValue = try parseStringUnitValue(&reader, key: key, locale: locale)
                            } else {
                                try reader.skipValue()
                            }
                            reader.skipWhitespace()
                            if reader.consumeIf(0x2C) { continue }
                            break
                        }
                    }
                    try reader.expectByte(0x7D) // '}'
                    guard let variantValue else {
                        throw Self.corrupted("Invalid plural variant \(category) for \(key) [\(locale)]")
                    }
                    result[category] = variantValue
                    reader.skipWhitespace()
                    if reader.consumeIf(0x2C) { continue }
                    break
                }
            }
            try reader.expectByte(0x7D) // '}'
            return result
        }

        static func parseContract(_ data: Data) throws -> Contract {
            try data.withUnsafeBytes { rawBuffer in
                let bytes = rawBuffer.bindMemory(to: UInt8.self)
                var reader = FastJSONReader(bytes: bytes)
                try reader.expectByte(0x7B) // '{'
                var schemaVersion: Int?
                var parameters: [String: [Parameter]]?
                var exactValues: [String: Exact]?
                var arrayLengths: [String: [String: Int]]?
                reader.skipWhitespace()
                if reader.peek() != 0x7D {
                    while true {
                        let field = try reader.readKeySlice()
                        try reader.expectByte(0x3A) // ':'
                        if reader.sliceEquals(field, Self.schemaVersionBytes) {
                            schemaVersion = Int(try reader.readInt64())
                        } else if reader.sliceEquals(field, Self.parametersBytes) {
                            parameters = try parseContractParameters(&reader)
                        } else if reader.sliceEquals(field, Self.exactValuesBytes) {
                            exactValues = try parseContractExactValues(&reader)
                        } else if reader.sliceEquals(field, Self.arrayLengthsBytes) {
                            arrayLengths = try parseContractArrayLengths(&reader)
                        } else {
                            try reader.skipValue()
                        }
                        reader.skipWhitespace()
                        if reader.consumeIf(0x2C) { continue }
                        break
                    }
                }
                try reader.expectByte(0x7D) // '}'
                reader.skipWhitespace()
                guard reader.isAtEnd,
                      let schemaVersion, let parameters, let exactValues, let arrayLengths else {
                    throw Self.corrupted("Invalid copy-contract.json root")
                }
                return Contract(schemaVersion: schemaVersion,
                                parameters: parameters,
                                exactValues: exactValues,
                                arrayLengths: arrayLengths)
            }
        }

        private static func parseContractParameters(_ reader: inout FastJSONReader) throws -> [String: [Parameter]] {
            try reader.expectByte(0x7B) // '{'
            var result: [String: [Parameter]] = [:]
            result.reserveCapacity(2_600)
            reader.skipWhitespace()
            if reader.peek() != 0x7D {
                while true {
                    let key = try reader.readString()
                    try reader.expectByte(0x3A) // ':'
                    try reader.expectByte(0x5B) // '['
                    var list: [Parameter] = []
                    reader.skipWhitespace()
                    if reader.peek() != 0x5D { // ']'
                        while true {
                            list.append(try parseParameterObject(&reader, key: key))
                            reader.skipWhitespace()
                            if reader.consumeIf(0x2C) { continue }
                            break
                        }
                    }
                    try reader.expectByte(0x5D) // ']'
                    result[key] = list
                    reader.skipWhitespace()
                    if reader.consumeIf(0x2C) { continue }
                    break
                }
            }
            try reader.expectByte(0x7D) // '}'
            return result
        }

        private static func parseParameterObject(_ reader: inout FastJSONReader, key: String) throws -> Parameter {
            try reader.expectByte(0x7B) // '{'
            var kind: String?
            var nullable: Bool?
            var values: [String]?
            reader.skipWhitespace()
            if reader.peek() != 0x7D {
                while true {
                    let field = try reader.readKeySlice()
                    try reader.expectByte(0x3A) // ':'
                    if reader.sliceEquals(field, Self.kindBytes) {
                        kind = try reader.readString()
                    } else if reader.sliceEquals(field, Self.nullableBytes) {
                        nullable = try reader.readBool()
                    } else if reader.sliceEquals(field, Self.valuesBytes) {
                        reader.skipWhitespace()
                        if reader.consumeNullIfPresent() {
                            values = nil
                        } else {
                            try reader.expectByte(0x5B) // '['
                            var parsed: [String] = []
                            reader.skipWhitespace()
                            if reader.peek() != 0x5D {
                                while true {
                                    parsed.append(try reader.readString())
                                    reader.skipWhitespace()
                                    if reader.consumeIf(0x2C) { continue }
                                    break
                                }
                            }
                            try reader.expectByte(0x5D) // ']'
                            values = parsed
                        }
                    } else {
                        try reader.skipValue()
                    }
                    reader.skipWhitespace()
                    if reader.consumeIf(0x2C) { continue }
                    break
                }
            }
            try reader.expectByte(0x7D) // '}'
            guard let kind, let nullable else {
                throw Self.corrupted("Invalid parameter entry for \(key)")
            }
            return Parameter(kind: kind, nullable: nullable, values: values)
        }

        private static func parseContractExactValues(_ reader: inout FastJSONReader) throws -> [String: Exact] {
            try reader.expectByte(0x7B) // '{'
            var result: [String: Exact] = [:]
            reader.skipWhitespace()
            if reader.peek() != 0x7D {
                while true {
                    let key = try reader.readString()
                    try reader.expectByte(0x3A) // ':'
                    result[key] = try parseExactObject(&reader)
                    reader.skipWhitespace()
                    if reader.consumeIf(0x2C) { continue }
                    break
                }
            }
            try reader.expectByte(0x7D) // '}'
            return result
        }

        private static func parseExactObject(_ reader: inout FastJSONReader) throws -> Exact {
            try reader.expectByte(0x7B) // '{'
            var argumentIndex: Int?
            var value: Int64?
            var key: String?
            var alternatives: [Exact]?
            reader.skipWhitespace()
            if reader.peek() != 0x7D {
                while true {
                    let field = try reader.readKeySlice()
                    try reader.expectByte(0x3A) // ':'
                    if reader.sliceEquals(field, Self.argumentIndexBytes) {
                        argumentIndex = Int(try reader.readInt64())
                    } else if reader.sliceEquals(field, Self.valueBytes) {
                        value = try reader.readInt64()
                    } else if reader.sliceEquals(field, Self.keyBytes) {
                        key = try reader.readString()
                    } else if reader.sliceEquals(field, Self.alternativesBytes) {
                        reader.skipWhitespace()
                        if reader.consumeNullIfPresent() {
                            alternatives = nil
                        } else {
                            try reader.expectByte(0x5B) // '['
                            var list: [Exact] = []
                            reader.skipWhitespace()
                            if reader.peek() != 0x5D {
                                while true {
                                    list.append(try parseExactObject(&reader))
                                    reader.skipWhitespace()
                                    if reader.consumeIf(0x2C) { continue }
                                    break
                                }
                            }
                            try reader.expectByte(0x5D) // ']'
                            alternatives = list
                        }
                    } else {
                        try reader.skipValue()
                    }
                    reader.skipWhitespace()
                    if reader.consumeIf(0x2C) { continue }
                    break
                }
            }
            try reader.expectByte(0x7D) // '}'
            guard let argumentIndex, let value, let key else {
                throw Self.corrupted("Invalid exact branch")
            }
            return Exact(argumentIndex: argumentIndex, value: value, key: key, alternatives: alternatives)
        }

        private static func parseContractArrayLengths(_ reader: inout FastJSONReader) throws -> [String: [String: Int]] {
            try reader.expectByte(0x7B) // '{'
            var result: [String: [String: Int]] = [:]
            reader.skipWhitespace()
            if reader.peek() != 0x7D {
                while true {
                    let locale = try reader.readString()
                    try reader.expectByte(0x3A) // ':'
                    try reader.expectByte(0x7B) // '{'
                    var inner: [String: Int] = [:]
                    reader.skipWhitespace()
                    if reader.peek() != 0x7D {
                        while true {
                            let entryKey = try reader.readString()
                            try reader.expectByte(0x3A) // ':'
                            inner[entryKey] = Int(try reader.readInt64())
                            reader.skipWhitespace()
                            if reader.consumeIf(0x2C) { continue }
                            break
                        }
                    }
                    try reader.expectByte(0x7D) // '}'
                    result[locale] = inner
                    reader.skipWhitespace()
                    if reader.consumeIf(0x2C) { continue }
                    break
                }
            }
            try reader.expectByte(0x7D) // '}'
            return result
        }

        private static let sourceLanguageBytes = Array("sourceLanguage".utf8)
        private static let stringsBytes = Array("strings".utf8)
        private static let localizationsBytes = Array("localizations".utf8)
        private static let stringUnitBytes = Array("stringUnit".utf8)
        private static let valueBytes = Array("value".utf8)
        private static let substitutionsBytes = Array("substitutions".utf8)
        private static let argNumBytes = Array("argNum".utf8)
        private static let variationsBytes = Array("variations".utf8)
        private static let pluralBytes = Array("plural".utf8)
        private static let schemaVersionBytes = Array("schemaVersion".utf8)
        private static let parametersBytes = Array("parameters".utf8)
        private static let exactValuesBytes = Array("exactValues".utf8)
        private static let arrayLengthsBytes = Array("arrayLengths".utf8)
        private static let kindBytes = Array("kind".utf8)
        private static let nullableBytes = Array("nullable".utf8)
        private static let valuesBytes = Array("values".utf8)
        private static let argumentIndexBytes = Array("argumentIndex".utf8)
        private static let keyBytes = Array("key".utf8)
        private static let alternativesBytes = Array("alternatives".utf8)

        private static func corrupted(_ description: String) -> DecodingError {
            DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: description))
        }
    }

    // MARK: - Zero-Copy UTF-8 Streaming JSON Reader

    private struct FastJSONReader {
        let bytes: UnsafeBufferPointer<UInt8>
        var index: Int = 0

        var isAtEnd: Bool { index >= bytes.count }

        @inline(__always)
        func peek() -> UInt8? {
            index < bytes.count ? bytes[index] : nil
        }

        @inline(__always)
        mutating func skipWhitespace() {
            let count = bytes.count
            var i = index
            while i < count {
                let b = bytes[i]
                if b == 0x20 || b == 0x0A || b == 0x0D || b == 0x09 {
                    i &+= 1
                } else {
                    break
                }
            }
            index = i
        }

        @inline(__always)
        mutating func expectByte(_ expected: UInt8) throws {
            skipWhitespace()
            guard index < bytes.count, bytes[index] == expected else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Unexpected JSON token"))
            }
            index &+= 1
        }

        @inline(__always)
        mutating func consumeIf(_ byte: UInt8) -> Bool {
            guard index < bytes.count, bytes[index] == byte else { return false }
            index &+= 1
            return true
        }

        mutating func consumeNullIfPresent() -> Bool {
            guard index &+ 4 <= bytes.count,
                  bytes[index] == 0x6E, bytes[index &+ 1] == 0x75,
                  bytes[index &+ 2] == 0x6C, bytes[index &+ 3] == 0x6C else {
                return false
            }
            index &+= 4
            return true
        }

        /// Reads a JSON object key as a raw byte range (zero allocations when unescaped).
        enum KeySlice {
            case raw(Range<Int>)
            case decoded([UInt8])
        }

        @inline(__always)
        mutating func readKeySlice() throws -> KeySlice {
            skipWhitespace()
            guard index < bytes.count, bytes[index] == 0x22 else { // '"'
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Expected JSON string key"))
            }
            index &+= 1
            let start = index
            let count = bytes.count
            var i = start
            while i < count {
                let b = bytes[i]
                if b == 0x22 {
                    index = i &+ 1
                    return .raw(start..<i)
                }
                if b == 0x5C { // '\'
                    index = start &- 1
                    return .decoded(Array(try readString().utf8))
                }
                if b < 0x20 {
                    throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Control char in JSON key"))
                }
                i &+= 1
            }
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Unterminated JSON key"))
        }

        @inline(__always)
        func sliceEquals(_ slice: KeySlice, _ target: [UInt8]) -> Bool {
            switch slice {
            case let .raw(range):
                guard range.count == target.count else { return false }
                var j = 0
                var i = range.lowerBound
                while j < target.count {
                    if bytes[i] != target[j] { return false }
                    i &+= 1
                    j &+= 1
                }
                return true
            case let .decoded(utf8):
                return utf8 == target
            }
        }

        mutating func readString() throws -> String {
            skipWhitespace()
            guard index < bytes.count, bytes[index] == 0x22 else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Expected JSON string"))
            }
            index &+= 1
            let start = index
            let count = bytes.count
            var i = start
            var hasEscape = false
            while i < count {
                let b = bytes[i]
                if b == 0x22 {
                    if !hasEscape {
                        let result = String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<i]), as: UTF8.self)
                        index = i &+ 1
                        return result
                    }
                    break
                }
                if b == 0x5C {
                    hasEscape = true
                    break
                }
                if b < 0x20 {
                    throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Control char in JSON string"))
                }
                i &+= 1
            }
            guard hasEscape else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Unterminated JSON string"))
            }
            return try readEscapedString(from: start, firstEscape: i)
        }

        private mutating func readEscapedString(from start: Int, firstEscape: Int) throws -> String {
            var output: [UInt8] = []
            output.reserveCapacity((firstEscape &- start) &+ 32)
            if firstEscape > start {
                output.append(contentsOf: bytes[start..<firstEscape])
            }
            var i = firstEscape
            let count = bytes.count
            while i < count {
                let b = bytes[i]
                if b == 0x22 {
                    index = i &+ 1
                    return String(decoding: output, as: UTF8.self)
                }
                if b == 0x5C {
                    i &+= 1
                    guard i < count else {
                        throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Truncated escape"))
                    }
                    switch bytes[i] {
                    case 0x22: output.append(0x22); i &+= 1
                    case 0x5C: output.append(0x5C); i &+= 1
                    case 0x2F: output.append(0x2F); i &+= 1
                    case 0x62: output.append(0x08); i &+= 1
                    case 0x66: output.append(0x0C); i &+= 1
                    case 0x6E: output.append(0x0A); i &+= 1
                    case 0x72: output.append(0x0D); i &+= 1
                    case 0x74: output.append(0x09); i &+= 1
                    case 0x75:
                        i &+= 1
                        let firstUnit = try readHex4(&i)
                        if (0xD800...0xDBFF).contains(firstUnit) {
                            guard i &+ 1 < count, bytes[i] == 0x5C, bytes[i &+ 1] == 0x75 else {
                                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Missing low surrogate"))
                            }
                            i &+= 2
                            let lowUnit = try readHex4(&i)
                            guard (0xDC00...0xDFFF).contains(lowUnit) else {
                                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Invalid low surrogate"))
                            }
                            let scalarValue = 0x10000 &+ ((UInt32(firstUnit &- 0xD800) << 10) | UInt32(lowUnit &- 0xDC00))
                            guard let scalar = UnicodeScalar(scalarValue) else {
                                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Invalid unicode scalar"))
                            }
                            output.append(contentsOf: scalar.utf8)
                        } else {
                            guard let scalar = UnicodeScalar(UInt32(firstUnit)) else {
                                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Invalid unicode scalar"))
                            }
                            output.append(contentsOf: scalar.utf8)
                        }
                    default:
                        throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Invalid JSON escape"))
                    }
                } else if b < 0x20 {
                    throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Control char in JSON string"))
                } else {
                    output.append(b)
                    i &+= 1
                }
            }
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Unterminated JSON string"))
        }

        private func readHex4(_ i: inout Int) throws -> UInt16 {
            guard i &+ 4 <= bytes.count else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Truncated \\u escape"))
            }
            var value: UInt16 = 0
            for _ in 0..<4 {
                let b = bytes[i]
                let digit: UInt16
                switch b {
                case 0x30...0x39: digit = UInt16(b &- 0x30)
                case 0x41...0x46: digit = UInt16(b &- 0x37)
                case 0x61...0x66: digit = UInt16(b &- 0x57)
                default:
                    throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Invalid hex digit"))
                }
                value = (value << 4) | digit
                i &+= 1
            }
            return value
        }

        mutating func readBool() throws -> Bool {
            skipWhitespace()
            if index &+ 4 <= bytes.count,
               bytes[index] == 0x74, bytes[index &+ 1] == 0x72,
               bytes[index &+ 2] == 0x75, bytes[index &+ 3] == 0x65 {
                index &+= 4
                return true
            }
            if index &+ 5 <= bytes.count,
               bytes[index] == 0x66, bytes[index &+ 1] == 0x61,
               bytes[index &+ 2] == 0x6C, bytes[index &+ 3] == 0x73,
               bytes[index &+ 4] == 0x65 {
                index &+= 5
                return false
            }
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Expected JSON bool"))
        }

        mutating func readInt64() throws -> Int64 {
            skipWhitespace()
            let start = index
            if index < bytes.count, bytes[index] == 0x2D { index &+= 1 }
            let digitsStart = index
            while index < bytes.count, bytes[index] >= 0x30 && bytes[index] <= 0x39 {
                index &+= 1
            }
            guard index > digitsStart else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Expected JSON integer"))
            }
            let raw = String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<index]), as: UTF8.self)
            guard let parsed = Int64(raw) else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Integer overflow"))
            }
            return parsed
        }

        mutating func skipObject() throws {
            try expectByte(0x7B)
            var depth = 1
            try skipBalanced(depth: &depth, open: 0x7B, close: 0x7D)
        }

        mutating func skipValue() throws {
            skipWhitespace()
            guard index < bytes.count else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Unexpected EOF"))
            }
            switch bytes[index] {
            case 0x7B: // '{'
                index &+= 1
                var depth = 1
                try skipBalanced(depth: &depth, open: 0x7B, close: 0x7D)
            case 0x5B: // '['
                index &+= 1
                var depth = 1
                try skipBalanced(depth: &depth, open: 0x5B, close: 0x5D)
            case 0x22: // '"'
                try skipString()
            case 0x74: // true
                _ = try readBool()
            case 0x66: // false
                _ = try readBool()
            case 0x6E: // null
                guard consumeNullIfPresent() else {
                    throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Invalid literal"))
                }
            case 0x2D, 0x30...0x39: // number
                while index < bytes.count {
                    let b = bytes[index]
                    if (b >= 0x30 && b <= 0x39) || b == 0x2D || b == 0x2B || b == 0x2E || b == 0x65 || b == 0x45 {
                        index &+= 1
                    } else {
                        break
                    }
                }
            default:
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Unexpected JSON value"))
            }
        }

        @inline(__always)
        private mutating func skipString() throws {
            index &+= 1 // opening '"'
            let count = bytes.count
            var i = index
            while i < count {
                let b = bytes[i]
                if b == 0x22 {
                    index = i &+ 1
                    return
                }
                if b == 0x5C {
                    i &+= 2
                } else {
                    i &+= 1
                }
            }
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Unterminated skipped string"))
        }

        @inline(__always)
        private mutating func skipBalanced(depth: inout Int, open: UInt8, close: UInt8) throws {
            let count = bytes.count
            var i = index
            while i < count && depth > 0 {
                let b = bytes[i]
                if b == 0x22 { // '"'
                    i &+= 1
                    while i < count {
                        let sb = bytes[i]
                        if sb == 0x22 { i &+= 1; break }
                        i &+= (sb == 0x5C ? 2 : 1)
                    }
                    continue
                }
                if b == open { depth &+= 1 }
                else if b == close { depth &-= 1 }
                i &+= 1
            }
            guard depth == 0 else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Unterminated JSON container"))
            }
            index = i
        }
    }

    // MARK: - Compact Per-Locale Binary Disk Cache (Vendored Bundle Only)

    private enum BinaryLocaleCache {
        private static let magic: [UInt8] = Array("ATUMCPY1".utf8)

        private static func cacheURL(cacheKey: String, locale: String) -> URL? {
            guard let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
                return nil
            }
            let safeLocale = locale.replacingOccurrences(of: "/", with: "_")
            return base
                .appendingPathComponent("AtumCopyCache", isDirectory: true)
                .appendingPathComponent("\(cacheKey)-\(safeLocale).bin", isDirectory: false)
        }

        static func read(cacheKey: String, locale: String) -> (knownKeys: Set<String>, table: [String: Localization])? {
            guard let url = cacheURL(cacheKey: cacheKey, locale: locale),
                  let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
                return nil
            }
            return decode(data)
        }

        static func writeAsync(cacheKey: String, locale: String,
                               knownKeys: Set<String>, table: [String: Localization]) {
            guard let url = cacheURL(cacheKey: cacheKey, locale: locale) else { return }
            Task.detached(priority: .utility) {
                let encoded = encode(knownKeys: knownKeys, table: table)
                let folder = url.deletingLastPathComponent()
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                do {
                    try encoded.write(to: url, options: .atomic)
                } catch { return }
                // Only prune completed files belonging to earlier catalog hashes.
                let manager = FileManager.default
                let names = (try? manager.contentsOfDirectory(atPath: folder.path)) ?? []
                for name in names where !name.hasPrefix(cacheKey + "-") {
                    guard name.range(of: #"^[0-9a-f]{64}-[A-Za-z0-9-]+\.bin$"#,
                                     options: .regularExpression) != nil else { continue }
                    try? manager.removeItem(at: folder.appendingPathComponent(name))
                }
            }
        }

        static func encode(knownKeys: Set<String>, table: [String: Localization]) -> Data {
            var bytes = Data()
            bytes.reserveCapacity(262_144)
            bytes.append(contentsOf: magic)
            appendUInt32(&bytes, UInt32(knownKeys.count))
            for key in knownKeys {
                appendString(&bytes, key)
                if let loc = table[key] {
                    bytes.append(1)
                    appendString(&bytes, loc.value)
                    let subs = loc.substitutions ?? [:]
                    appendUInt16(&bytes, UInt16(subs.count))
                    for (name, sub) in subs {
                        appendString(&bytes, name)
                        appendInt32(&bytes, Int32(sub.argNum))
                        appendUInt16(&bytes, UInt16(sub.plural.count))
                        for (cat, variant) in sub.plural {
                            appendString(&bytes, cat)
                            appendString(&bytes, variant)
                        }
                    }
                } else {
                    bytes.append(0)
                }
            }
            let checksum = fnv1a32(bytes)
            appendUInt32(&bytes, checksum)
            return bytes
        }

        static func decode(_ data: Data) -> (knownKeys: Set<String>, table: [String: Localization])? {
            guard data.count >= magic.count + 8 else { return nil }
            return data.withUnsafeBytes { rawBuffer in
                let buf = rawBuffer.bindMemory(to: UInt8.self)
                let payloadEnd = buf.count - 4
                for idx in 0..<magic.count where buf[idx] != magic[idx] { return nil }
                var checksumOffset = payloadEnd
                guard let storedChecksum = readUInt32(buf, &checksumOffset, limit: buf.count),
                      storedChecksum == fnv1a32(UnsafeBufferPointer(rebasing: buf[0..<payloadEnd])) else {
                    return nil
                }
                var offset = magic.count
                guard let count = readUInt32(buf, &offset, limit: payloadEnd),
                      Int(count) <= (payloadEnd - offset) / 5 else { return nil }
                var knownKeys = Set<String>()
                knownKeys.reserveCapacity(Int(count))
                var table: [String: Localization] = [:]
                table.reserveCapacity(Int(count))
                for _ in 0..<count {
                    guard let key = readString(buf, &offset, limit: payloadEnd),
                          offset < payloadEnd else { return nil }
                    let hasLoc = buf[offset]
                    offset &+= 1
                    knownKeys.insert(key)
                    if hasLoc == 1 {
                        guard let value = readString(buf, &offset, limit: payloadEnd),
                              let subCount = readUInt16(buf, &offset, limit: payloadEnd) else { return nil }
                        var subs: [String: Substitution]?
                        if subCount > 0 {
                            var parsedSubs: [String: Substitution] = [:]
                            parsedSubs.reserveCapacity(Int(subCount))
                            for _ in 0..<subCount {
                                guard let name = readString(buf, &offset, limit: payloadEnd),
                                      let argNumRaw = readInt32(buf, &offset, limit: payloadEnd),
                                      let pluralCount = readUInt16(buf, &offset, limit: payloadEnd) else { return nil }
                                var plural: [String: String] = [:]
                                plural.reserveCapacity(Int(pluralCount))
                                for _ in 0..<pluralCount {
                                    guard let cat = readString(buf, &offset, limit: payloadEnd),
                                          let variant = readString(buf, &offset, limit: payloadEnd) else { return nil }
                                    plural[cat] = variant
                                }
                                parsedSubs[name] = Substitution(argNum: Int(argNumRaw), plural: plural)
                            }
                            subs = parsedSubs
                        }
                        table[key] = Localization(value: value, substitutions: subs)
                    } else if hasLoc != 0 {
                        return nil
                    }
                }
                guard offset == payloadEnd else { return nil }
                return (knownKeys, table)
            }
        }

        private static func appendUInt16(_ data: inout Data, _ value: UInt16) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        private static func appendUInt32(_ data: inout Data, _ value: UInt32) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        private static func appendInt32(_ data: inout Data, _ value: Int32) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        private static func appendString(_ data: inout Data, _ value: String) {
            let utf8 = value.utf8
            appendUInt32(&data, UInt32(utf8.count))
            data.append(contentsOf: utf8)
        }

        private static func readUInt16(_ buf: UnsafeBufferPointer<UInt8>, _ offset: inout Int, limit: Int) -> UInt16? {
            guard offset &+ 2 <= limit else { return nil }
            let value = UInt16(buf[offset]) | (UInt16(buf[offset &+ 1]) << 8)
            offset &+= 2
            return value
        }

        private static func readUInt32(_ buf: UnsafeBufferPointer<UInt8>, _ offset: inout Int, limit: Int) -> UInt32? {
            guard offset &+ 4 <= limit else { return nil }
            let value = UInt32(buf[offset])
                | (UInt32(buf[offset &+ 1]) << 8)
                | (UInt32(buf[offset &+ 2]) << 16)
                | (UInt32(buf[offset &+ 3]) << 24)
            offset &+= 4
            return value
        }

        private static func readInt32(_ buf: UnsafeBufferPointer<UInt8>, _ offset: inout Int, limit: Int) -> Int32? {
            readUInt32(buf, &offset, limit: limit).map { Int32(bitPattern: $0) }
        }

        private static func readString(_ buf: UnsafeBufferPointer<UInt8>, _ offset: inout Int, limit: Int) -> String? {
            guard let length = readUInt32(buf, &offset, limit: limit) else { return nil }
            let count = Int(length)
            guard offset &+ count <= limit else { return nil }
            let value = String(decoding: UnsafeBufferPointer(rebasing: buf[offset..<(offset &+ count)]), as: UTF8.self)
            offset &+= count
            return value
        }

        private static func fnv1a32(_ data: Data) -> UInt32 {
            data.withUnsafeBytes { raw in fnv1a32(raw.bindMemory(to: UInt8.self)) }
        }

        private static func fnv1a32(_ buf: UnsafeBufferPointer<UInt8>) -> UInt32 {
            var hash: UInt32 = 2_166_136_261
            for byte in buf {
                hash ^= UInt32(byte)
                hash = hash &* 16_777_619
            }
            return hash
        }
    }

    private static let vendoredCache = OSAllocatedUnfairLock<Storage?>(initialState: nil)

    private let storage: Storage
    public let locales: Set<String>

    public init() throws {
        let manifest = try AtumDesign.manifest()
        let manifestLocales = Set(manifest.locales)
        let initial: Set<String> = manifestLocales.contains("en") ? ["en"] : manifestLocales
        storage = try Self.sharedVendoredStorage(locales: manifestLocales, initialLocales: initial,
                                                 cacheKey: manifest.files["Localizable.xcstrings"])
        locales = storage.locales
    }

    /// Cold-launch fast path: decodes only `preferredLocale` into the shared
    /// vendored table (using the on-disk binary cache when warm, else zero-copy
    /// mmap UTF-8 scanning); any other locale loads lazily on demand.
    public init(preferredLocale: String) throws {
        let manifest = try AtumDesign.manifest()
        let manifestLocales = Set(manifest.locales)
        let initial: Set<String> = manifestLocales.contains(preferredLocale)
            ? [preferredLocale]
            : (manifestLocales.contains("en") ? ["en"] : manifestLocales)
        storage = try Self.sharedVendoredStorage(locales: manifestLocales, initialLocales: initial,
                                                 cacheKey: manifest.files["Localizable.xcstrings"])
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
                              contractLoader: nil,
                              locales: locales,
                              initialLocales: initial,
                              cacheKey: nil)
        self.locales = locales
    }

    private static func sharedVendoredStorage(locales: Set<String>,
                                              initialLocales: Set<String>,
                                              cacheKey: String?) throws -> Storage {
        if let cached = vendoredCache.withLock({ $0 }) {
            return cached
        }
        let created = try Storage(
            catalogLoader: { try AtumDesign.mappedData(for: "Localizable.xcstrings") },
            contractData: nil,
            contractLoader: { try AtumDesign.mappedData(for: "copy-contract.json") },
            locales: locales,
            initialLocales: initialLocales,
            cacheKey: cacheKey
        )
        return vendoredCache.withLock { cached in
            if let existing = cached { return existing }
            cached = created
            return created
        }
    }

    package var loadedLocales: Set<String> { storage.loadedLocales }

    package static func binaryCacheRoundTripCheck(catalogData: Data, locale: String) throws -> Bool {
        let (keys, tables) = try Storage.parseCatalog(catalogData, locales: [locale])
        guard let table = tables[locale] else { return false }
        let encoded = BinaryLocaleCache.encode(knownKeys: keys, table: table)
        guard let decoded = BinaryLocaleCache.decode(encoded) else { return false }
        return decoded.knownKeys == keys && decoded.table == table
    }

    public func contains(_ key: String) -> Bool { storage.knownKeys.contains(key) }

    /// The argument kinds (`"string"` or `"number"`) the export declares for a
    /// key, in order, or nil when the key has no contract entry.
    public func parameterKinds(_ key: String) -> [String]? {
        (try? storage.resolvedContract())?.parameters[key]?.map(\.kind)
    }

    public func text(_ key: String, locale: String, arguments: [Argument] = []) throws -> String {
        guard locales.contains(locale) else { throw CopyError.unsupportedLocale(locale) }
        guard storage.knownKeys.contains(key) else { throw CopyError.missingKey(key) }

        // Even a literal may require a choice argument folded into its key.
        // Load the contract on first use and validate identically in Release.
        let contract = try storage.resolvedContract()
        guard let parameters = contract.parameters[key] else {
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
        let contract = try storage.resolvedContract()
        guard let length = contract.arrayLengths[locale]?[key] else { throw CopyError.missingKey(key) }
        return length
    }
}
