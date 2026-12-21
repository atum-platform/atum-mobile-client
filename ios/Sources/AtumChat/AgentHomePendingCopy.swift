import Foundation

/// The "where it lives" words the pinned design export does not carry yet,
/// with the exact values of desktop's `agent-home-copy.ts` `words` tables
/// (atum-app `050ede8edf5`), generated from that file for every locale the
/// pin supports, so Japanese and Chinese never fall back to English (D-8).
/// The app asks the pin for `src.matrix.agent-home-copy.words.<rawValue>`
/// first; these answer until the next `export:mobile` pin carries the key.
/// Nothing here is hand-edited into `ios/Vendor/AtumDesign`.
public enum AgentHomePendingCopy {
    public enum Key: String, CaseIterable, Sendable {
        case finding = "finding"
        case unknownPlace = "unknownPlace"
        case retryRead = "retryRead"
        case unavailableFallback = "unavailableFallback"
        case unavailableOffline = "unavailableReasons.offline"
        case unavailableVersionUnsupported = "unavailableReasons.version_unsupported"
        case unavailableHomeConflict = "unavailableReasons.home_conflict"
        case unavailableCatalog = "unavailableReasons.catalog_unavailable"
        case readinessAsleep = "readinessAsleep"
        case readinessUnavailable = "readinessUnavailable"
        case acceptCheckpointLoss = "acceptCheckpointLoss"
        case lastCheckpoint = "lastCheckpoint"
        case unnamedMac = "place"
        case refusalTargetUnavailable = "refusals.target_unavailable"
        case refusalConnectionUnavailable = "refusals.connection_unavailable"
        case refusalCatalogStale = "refusals.catalog_stale"
        case refusalNotEligible = "refusals.not_eligible"
        case refusalUnknownExportClass = "refusals.unknown_export_class"
        case refusalCloudVersion = "refusals.cloud_controller_version_unsupported"
        case refusalModelUnavailable = "refusals.model_unavailable"
        case refusalCurrentHomeUnreachable = "refusals.current_home_unreachable"
        case issueTargetUnavailable = "issues.target_unavailable"
        case endedFallback = "endedFallback"
    }

    private static let tables: [String: [Key: String]] = AtumCopyTable.load(
        named: "AgentHomePendingCopy", bundle: AtumCopyTable.resourceBundle
    ).byLocale()

    public static let locales = ["en", "ja", "vi", "zh", "zh-Hant"]

    /// The export key the pin will carry, or nil where desktop's word is a
    /// function the pin cannot carry as-is (`place("")`, "Another Mac").
    public static func exportKey(_ key: Key) -> String? {
        key == .unnamedMac ? nil : "src.matrix.agent-home-copy.words." + key.rawValue
    }

    /// The pending value in `locale` (English for a locale without a table),
    /// with `argument` in place of `%1$@`.
    public static func text(_ key: Key, locale: String, argument: String? = nil) -> String {
        let template = tables[locale]?[key] ?? tables["en"]?[key] ?? key.rawValue
        guard let argument else { return template }
        return template.replacingOccurrences(of: "%1$@", with: argument)
    }
}
