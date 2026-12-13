import AtumChat
import Foundation

/// Redesign train T2's words (`RD-1b`, `RD-3`, `RD-4`, `RD-5`): the pinned
/// export first, then the locked five-locale PENDING-COPY
/// (`RedesignPendingCopy`), with no wording change when the next pin carries
/// the keys. Placeholders go in by name; the export takes them in its
/// positional order (`RedesignPendingCopy.Key.placeholders`), numbers as
/// numbers where the export declares one.
@MainActor
enum RedesignCopy {
    static func text(_ key: RedesignPendingCopy.Key, design: LiveDesign, values: [String: String] = [:]) -> String {
        if design.copy.contains(key.exportKey) {
            return design.text(key.exportKey, words: key.placeholders.map { values[$0] ?? "" })
        }
        return RedesignPendingCopy.text(key, locale: design.locale, values: values)
    }

    /// "{sent} of {total}" for one measured upload attempt, in the system's
    /// file-size words for the app language.
    static func byteProgress(sent: Int64, total: Int64, design: LiveDesign) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        return text(.captureAccessoryByteProgress, design: design,
                    values: ["sent": formatter.string(fromByteCount: sent),
                             "total": formatter.string(fromByteCount: total)])
    }

    /// A one/many pair: the `…One` key for exactly one, else `…Count`.
    static func count(_ one: RedesignPendingCopy.Key, _ many: RedesignPendingCopy.Key, _ count: Int,
                      design: LiveDesign) -> String {
        count == 1 ? text(one, design: design) : text(many, design: design, values: ["count": String(count)])
    }
}
