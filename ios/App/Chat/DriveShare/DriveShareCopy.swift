import AtumDesign
import Foundation

/// The words of Drive "Share access" (identity-forward/1). Shared verbs come
/// from the pinned export (`chat-copy` forward words, `desktop.common`). The
/// share-specific lines are PENDING-COPY: proposed phone keys under
/// `mobilePhoneCopy.driveShare.`, read from the export once it carries them and
/// from `DriveSharePendingCopy` until then (`tests/test_copy_keys_in_pin.py`).
/// The desktop lane's own words should land under the same keys in
/// `mobile-copy.ts` so both clients say the same thing.
@MainActor
struct DriveShareCopy {
    let design: LiveDesign

    // Pinned
    var search: String { design.text("src.matrix.chat-copy.copies.forwardSearch") }
    var send: String { design.text("src.matrix.chat-copy.copies.forwardSend") }
    var empty: String { design.text("src.matrix.chat-copy.copies.forwardEmpty") }
    var sent: String { design.text("src.matrix.chat-copy.copies.sent") }
    var retry: String { design.text("src.matrix.chat-copy.copies.retry") }
    var failed: String { design.text("src.matrix.chat-copy.copies.errorGeneric") }
    var cancel: String { design.text("desktop.common.cancel") }

    // PENDING-COPY:mobilePhoneCopy.driveShare.*
    var sendTitle: String { pending("src.matrix.mobile-copy.mobilePhoneCopy.driveShare.sendTitle") }
    var shareAccess: String { pending("src.matrix.mobile-copy.mobilePhoneCopy.driveShare.shareAccess") }
    var shareAccessNote: String { pending("src.matrix.mobile-copy.mobilePhoneCopy.driveShare.shareAccessNote") }
    var shareAccessEncrypted: String {
        pending("src.matrix.mobile-copy.mobilePhoneCopy.driveShare.shareAccessEncrypted")
    }
    var sendCopy: String { pending("src.matrix.mobile-copy.mobilePhoneCopy.driveShare.sendCopy") }
    var sendCopyNote: String { pending("src.matrix.mobile-copy.mobilePhoneCopy.driveShare.sendCopyNote") }
    var alreadyShared: String { pending("src.matrix.mobile-copy.mobilePhoneCopy.driveShare.alreadyShared") }
    var sending: String { pending("src.matrix.mobile-copy.mobilePhoneCopy.driveShare.sending") }
    var sharedFile: String { pending("src.matrix.mobile-copy.mobilePhoneCopy.driveShare.sharedFile") }
    var sharedWithYou: String { pending("src.matrix.mobile-copy.mobilePhoneCopy.driveShare.sharedWithYou") }
    var sharedByYou: String { pending("src.matrix.mobile-copy.mobilePhoneCopy.driveShare.sharedByYou") }
    var pendingDelivery: String { pending("src.matrix.mobile-copy.mobilePhoneCopy.driveShare.pending") }
    var open: String { pending("src.matrix.mobile-copy.mobilePhoneCopy.driveShare.open") }
    var opening: String { pending("src.matrix.mobile-copy.mobilePhoneCopy.driveShare.opening") }
    var revoked: String { pending("src.matrix.mobile-copy.mobilePhoneCopy.driveShare.revoked") }
    var unavailable: String { pending("src.matrix.mobile-copy.mobilePhoneCopy.driveShare.unavailable") }
    var stopSharing: String { pending("src.matrix.mobile-copy.mobilePhoneCopy.driveShare.stopSharing") }
    var stopSharingTitle: String { pending("src.matrix.mobile-copy.mobilePhoneCopy.driveShare.stopSharingTitle") }
    var stopSharingBody: String { pending("src.matrix.mobile-copy.mobilePhoneCopy.driveShare.stopSharingBody") }
    var keepNote: String { pending("src.matrix.mobile-copy.mobilePhoneCopy.driveShare.keepNote") }

    /// The export wins once it carries the key; until then the phone's
    /// proposed words in the person's language, else English.
    private func pending(_ key: String) -> String {
        if design.copy.contains(key) { return design.text(key) }
        let suffix = String(key.dropFirst(DriveSharePendingCopy.root.count))
        guard key.hasPrefix(DriveSharePendingCopy.root), let values = DriveSharePendingCopy.table[suffix] else {
            preconditionFailure("Missing pending Drive share copy: \(suffix)")
        }
        return values[design.locale] ?? values["en"]!
    }
}
