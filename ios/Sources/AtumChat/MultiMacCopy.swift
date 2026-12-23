import Foundation

/// Words for the Mac priority list, the "Answered on {Mac}" line and the Work
/// Mac access states (`REQ-MULTIMAC-T3-FAILOVER-01`, copy lock C0 §2-§4).
///
/// PENDING-COPY: none of these keys is in the pinned design export yet. The
/// table is the lock's own bundle, byte for byte, so its placeholders keep
/// their names (`{macName}`, `{rank}`). The lock covers English and
/// Vietnamese; every other app language reads English until it is translated.
public enum MultiMacCopy {
    public enum Key: String, CaseIterable, Sendable {
        case prioritySectionTitle = "priority.section_title"
        case priorityHelpLine = "priority.help_line"
        case priorityLoading = "priority.loading"
        case priorityEmptyTitle = "priority.empty_title"
        case priorityEmptyBody = "priority.empty_body"
        /// Only after a verified read of an empty order, never after a failure.
        case priorityAutomatic = "priority.automatic"
        case priorityAutomaticDescription = "priority.automatic_description"
        case priorityResetToAutomatic = "priority.reset_to_automatic"
        case priorityExclusivePinBanner = "priority.exclusive_pin_banner"
        case priorityExclusivePinBannerUnnamed = "priority.exclusive_pin_banner_unnamed"
        case priorityPartialNote = "priority.partial_note"
        case prioritySaving = "priority.saving"
        case prioritySavedPendingSync = "priority.saved_pending_sync"
        case priorityConflict = "priority.conflict_409"
        case priorityErrorRead = "priority.error_read"
        case priorityErrorWrite = "priority.error_write"
        case priorityDenied = "priority.denied"
        case priorityRetry = "priority.retry"
        case priorityRankLabel = "priority.rank_label"
        case priorityOnline = "priority.online"
        case priorityAsleep = "priority.asleep"
        case priorityOffline = "priority.offline"
        /// Only when the platform says the Mac is company-only.
        case priorityCompanyOnly = "priority.company_only"
        case priorityCompanyOnlyHint = "priority.company_only_hint"
        case priorityStatusUnknown = "priority.status_unknown"
        /// The desktop's tag for its own Mac. An iPhone never has one to draw.
        case priorityThisMac = "priority.this_mac"
        case priorityDragHandleA11y = "priority.drag_handle_a11y"
        case priorityMoveUpA11y = "priority.move_up_a11y"
        case priorityMoveDownA11y = "priority.move_down_a11y"
        case priorityRemoveA11y = "priority.remove_a11y"

        case servedOnMac = "served.served_on_mac"
        case servedOnMacA11y = "served.served_on_mac_a11y"

        case controlPairing = "control.pairing"
        case controlPairingDetail = "control.pairing_detail"
        case controlPairingDetailUnnamed = "control.pairing_detail_unnamed"
        case controlReconnecting = "control.reconnecting"
        case controlReconnectingDetail = "control.reconnecting_detail"
        case controlReconnectingDetailUnnamed = "control.reconnecting_detail_unnamed"
        case controlSessionExpired = "control.session_expired"
        case controlSessionExpiredTitle = "control.session_expired_title"
        case controlSessionExpiredTitleUnnamed = "control.session_expired_title_unnamed"
        case controlSessionExpiredBody = "control.session_expired_body"
        /// Only on a confirmed removal or revocation, never on an outage.
        case controlAccessRevoked = "control.access_revoked"
        case controlAccessRevokedTitle = "control.access_revoked_title"
        case controlAccessRevokedTitleUnnamed = "control.access_revoked_title_unnamed"
        case controlAccessRevokedBody = "control.access_revoked_body"
        case controlUpdateRequired = "control.update_required"
        case controlUpdateRequiredTitle = "control.update_required_title"
        case controlUpdateRequiredBody = "control.update_required_body"
        case controlUpdateRequiredBodyUnnamed = "control.update_required_body_unnamed"
        case controlTemporarilyUnavailable = "control.temporarily_unavailable"
        case controlTemporarilyUnavailableTitle = "control.temporarily_unavailable_title"
        case controlTemporarilyUnavailableBody = "control.temporarily_unavailable_body"
        case controlReconnectAction = "control.reconnect_action"
        case controlTryAgainAction = "control.try_again_action"
    }

    /// The lock's own locales.
    public static let locales = ["en", "vi"]

    /// The value in `locale`, else English, with the named placeholders filled.
    public static func text(_ key: Key, locale: String, macName: String? = nil, rank: Int? = nil) -> String {
        fill(table.text(key.rawValue, locale: locale), macName: macName, rank: rank)
    }

    /// Fills each placeholder in one pass, so a Mac whose own name reads like
    /// a placeholder is shown as it is.
    public static func fill(_ template: String, macName: String?, rank: Int?) -> String {
        var result = "", rest = Substring(template)
        while let open = rest.firstIndex(of: "{") {
            result += rest[..<open]
            rest = rest[open...]
            if let macName, rest.hasPrefix("{macName}") {
                result += macName
                rest = rest.dropFirst("{macName}".count)
            } else if let rank, rest.hasPrefix("{rank}") {
                result += String(rank)
                rest = rest.dropFirst("{rank}".count)
            } else {
                result.append("{")
                rest = rest.dropFirst()
            }
        }
        return result + rest
    }

    static let table = AtumCopyTable.load(named: "MultiMacCopy", bundle: AtumCopyTable.resourceBundle)
}

/// A Mac's own name, cleaned for a sentence. Nil when nothing readable is
/// left or the name would show an identifier; the caller then uses words that
/// name no Mac.
public enum MacDisplayName {
    public static func sanitized(_ raw: String?) -> String? {
        guard let raw else { return nil }
        // Controls and format characters could reorder or hide text around the name.
        let visible = String(String.UnicodeScalarView(raw.unicodeScalars.map { scalar -> Unicode.Scalar in
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: " "
            default: scalar
            }
        }.filter { $0.properties.generalCategory != .format || $0 == "\u{200D}" }))
        let name = visible.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !name.isEmpty, name.unicodeScalars.count <= 64,
              !(name.hasPrefix("@") && name.contains(":")),
              name.range(of: "[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}", options: .regularExpression) == nil
        else { return nil }
        return name
    }
}
