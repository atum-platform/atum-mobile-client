import Foundation

/// Reusable loader for bundled JSON localized copy tables (`key -> [locale: text]`).
///
/// Copy namespaces store a single `static let` loaded from their package bundle via Swift's
/// thread-safe lazy initialization (`dispatch_once`), so disk I/O happens at most once
/// per table and subsequent lookups are pure in-memory reads (`Sendable`).
public struct AtumCopyTable: Sendable, Equatable {
    /// Raw entries keyed by `keyRawValue -> [locale: text]`.
    public let entries: [String: [String: String]]

    private final class BundleFinder {}
    public static let resourceBundle = findBundle("AtumDesign_AtumChat")
    package static let nativeAPIBundle = findBundle("AtumDesign_AtumNativeAPI")

    // SwiftPM's generated Bundle.module traps if the entire bundle is absent.
    // Use the same search roots, also checking the containing app for extensions.
    static func findBundle(_ name: String) -> Bundle? {
        let main = Bundle.main.bundleURL
        let finder = Bundle(for: BundleFinder.self)
        var roots = [
            Bundle.main.resourceURL,
            finder.resourceURL,
            main,
            finder.bundleURL,
            finder.bundleURL.deletingLastPathComponent(),
        ]
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        if let path = environment["PACKAGE_RESOURCE_BUNDLE_PATH"] ?? environment["PACKAGE_RESOURCE_BUNDLE_URL"] {
            roots.insert(URL(fileURLWithPath: path), at: 0)
        }
        #endif
        if main.pathExtension == "appex" {
            let containingApp = main.deletingLastPathComponent().deletingLastPathComponent()
            roots.append(containingApp)
            roots.append(containingApp.appendingPathComponent("Frameworks", isDirectory: true))
        }
        for case let root? in roots {
            if let bundle = Bundle(url: root.appendingPathComponent(name + ".bundle")) {
                return bundle
            }
        }
        return nil
    }

    public init(entries: [String: [String: String]] = [:]) {
        self.entries = entries
    }

    /// Decodes a `key -> [locale: text]` JSON payload. Returns an empty table on failure.
    public init(jsonData: Data) {
        let decoded = try? JSONDecoder().decode([String: [String: String]].self, from: jsonData)
        self.entries = decoded ?? [:]
    }

    /// Loads `<resource>.json` from `bundle` (e.g. `Bundle.module`).
    /// Falls back to an empty table if the resource is missing or malformed so
    /// callers degrade gracefully rather than crashing.
    public static func load(named resource: String, bundle: Bundle?) -> AtumCopyTable {
        guard let url = bundle?.url(forResource: resource, withExtension: "json"),
              let data = try? Data(contentsOf: url)
        else {
            return AtumCopyTable()
        }
        return AtumCopyTable(jsonData: data)
    }

    /// Normalizes any BCP-47 / POSIX locale spelling onto the supported table keys:
    /// `zh-Hant` (`zh-Hant*`, `zh-TW`, `zh-HK`, `zh-MO`), `zh` (or `zh-Hans` when
    /// `simplifiedChinese == "zh-Hans"`), `vi`, `ja`, `ko`, `en`, or the 2-letter prefix.
    public static func normalizeLocale(_ locale: String, simplifiedChinese: String = "zh") -> String {
        let code = locale
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
        if code.hasPrefix("zh-hant") || code.hasPrefix("zh-tw") || code.hasPrefix("zh-hk") || code.hasPrefix("zh-mo") {
            return "zh-Hant"
        }
        if code.hasPrefix("zh") {
            return simplifiedChinese
        }
        if code.hasPrefix("vi") { return "vi" }
        if code.hasPrefix("ja") { return "ja" }
        if code.hasPrefix("ko") { return "ko" }
        if code.hasPrefix("en") { return "en" }
        return String(code.prefix(2))
    }

    /// Looks up `key` in `locale`, falling back to normalized locale, `"en"`, then `key`.
    public func text(_ key: String, locale: String, simplifiedChinese: String = "zh") -> String {
        guard let row = entries[key] else { return key }
        if let exact = row[locale] { return exact }
        let normalized = Self.normalizeLocale(locale, simplifiedChinese: simplifiedChinese)
        return row[normalized] ?? row["en"] ?? key
    }

    /// Projects the table into `[locale: [Key: String]]` for namespaces indexed by locale first.
    public func byLocale<Key: RawRepresentable & Hashable>() -> [String: [Key: String]]
    where Key.RawValue == String {
        var result: [String: [Key: String]] = [:]
        for (rawKey, locales) in entries {
            guard let key = Key(rawValue: rawKey) else { continue }
            for (locale, value) in locales {
                result[locale, default: [:]][key] = value
            }
        }
        return result
    }

    /// Projects the table into `[locale: [String: String]]` for string-keyed namespaces indexed by locale first.
    public func byLocale() -> [String: [String: String]] {
        var result: [String: [String: String]] = [:]
        for (rawKey, locales) in entries {
            for (locale, value) in locales {
                result[locale, default: [:]][rawKey] = value
            }
        }
        return result
    }

    // Keep reviewed rows in Swift when duplicating them in every app and
    // extension resource bundle would add App Review watch-list hits.
    func byLocale<Key: RawRepresentable & Hashable>(including rows: [Key: [String: String]]) -> [String: [Key: String]]
    where Key.RawValue == String {
        var result: [String: [Key: String]] = byLocale()
        for (key, locales) in rows {
            for (locale, value) in locales {
                result[locale, default: [:]][key] = value
            }
        }
        return result
    }

    /// Projects the table into `[Key: [String: String]]` for namespaces indexed by key first.
    public func byKey<Key: RawRepresentable & Hashable>() -> [Key: [String: String]]
    where Key.RawValue == String {
        var result: [Key: [String: String]] = [:]
        result.reserveCapacity(entries.count)
        for (rawKey, locales) in entries {
            guard let key = Key(rawValue: rawKey) else { continue }
            result[key] = locales
        }
        return result
    }
}
