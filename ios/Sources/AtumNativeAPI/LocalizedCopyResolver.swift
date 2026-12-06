import Foundation

/// Deterministic BCP-47 locale key validation and localized-copy resolution shared
/// across app-declared wire contracts (`RouteLabel`, `RawAppPanel.Tag`,
/// `StoreLocalizedCopy`, `AppLocalizedCopy`, `LookPack`, `OpenAgentListing`).
public enum LocalizedCopyResolver {
    /// Shared BCP-47 locale key pattern (2–35 chars): primary language subtag
    /// (`[a-z]{2,3}`) plus zero or more `-<subtag>` components (`[A-Za-z0-9]{2,8}`).
    public static let bcp47KeyPattern = "[a-z]{2,3}(?:-[A-Za-z0-9]{2,8})*"
    public static let minimumKeyLength = 2
    public static let maximumKeyLength = 35
    public static let maximumLocaleCount = 16

    /// Normalizes a BCP-47 locale tag for comparison (`_` -> `-`, trimmed, lowercased).
    public static func normalizeTag(_ locale: String) -> String {
        locale
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
            .lowercased()
    }

    /// Resolves a localized string from a BCP-47 keyed map in deterministic order:
    /// 1. Exact case-insensitive match (normalizing `_` -> `-`, e.g. `zh-Hant` matches `zh-hant`)
    /// 2. Language + Script (or multi-subtag) prefix (`zh-Hant-TW` -> `zh-Hant`, `zh-Hans-CN` -> `zh-Hans`)
    /// 3. Base language subtag (`en-US` -> `en`, `ja-JP` -> `ja`, `vi-VN` -> `vi`, `zh-CN` -> `zh`, `zh-Hans-CN` -> `zh`)
    /// 4. `"en"`
    /// 5. `"vi"`
    /// 6. First non-empty value (sorted deterministically by key)
    /// 7. `fallback`
    public static func resolve(_ values: [String: String], locale: String, fallback: String = "") -> String {
        let usable = values
            .filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.key < $1.key }
            .map { (key: $0.key, normalized: normalizeTag($0.key), value: $0.value) }
        guard !usable.isEmpty else { return fallback }

        func match(_ normalizedTag: String, exact: String? = nil) -> String? {
            if let exact, let hit = usable.first(where: { $0.key == exact }) {
                return hit.value
            }
            return usable.first(where: { $0.normalized == normalizedTag })?.value
        }

        let trimmed = locale
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
        let normalized = trimmed.lowercased()
        let subtags = normalized.split(separator: "-").map(String.init)

        // 1. Exact case-insensitive match
        if !normalized.isEmpty, let hit = match(normalized, exact: trimmed) {
            return hit
        }

        // 2. Language + Script (and longer multi-subtag) prefixes
        if subtags.count >= 3 {
            for length in stride(from: subtags.count - 1, through: 2, by: -1) {
                let prefix = subtags.prefix(length).joined(separator: "-")
                if let hit = match(prefix) {
                    return hit
                }
            }
        }

        // 3. Base language subtag
        if subtags.count >= 2, let hit = match(subtags[0]) {
            return hit
        }

        // 4. English fallback
        if let hit = match("en") {
            return hit
        }

        // 5. Vietnamese fallback
        if let hit = match("vi") {
            return hit
        }

        // 6. First non-empty value (sorted deterministically by key)
        if let first = usable.first {
            return first.value
        }

        // 7. Caller fallback
        return fallback
    }
}
