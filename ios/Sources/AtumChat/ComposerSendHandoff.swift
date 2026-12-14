import Foundation

/// Desktop's `sending` (which hides the voice-note mic) lasts from the tap
/// until the server accepts the message. The phone clears the draft at the
/// tap (B6), but the message's own row reaches the transcript only after the
/// dispatch fence and the SDK's queue answer. Between the two nothing showed
/// a send on its way, so the mic popped in for those frames and out again
/// when the local echo landed (anti-blip, 2026-12-14).
///
/// This holds `sending` from the tap until the transcript shows the send's
/// own row (its local echo or held row: an own, local, content row that was
/// not there at the tap), or until the send gives up before reaching the SDK
/// (refused, restored to the composer). Plain values; the store owns one.
public struct ComposerSendHandoff: Equatable, Sendable {
    /// Taps whose row has not appeared yet.
    private var expected = 0
    /// This device's own rows at the first pending tap.
    private var baseline = Set<String>()

    public init() {}

    /// A tap is still on its way to the transcript.
    public var isPending: Bool { expected > 0 }

    /// The person sent something; `rows` is the transcript at the tap.
    public mutating func began(rows: [ChatRow]) {
        if expected == 0 { baseline = Self.ownLocalRowIDs(rows) }
        expected += 1
    }

    /// A new transcript reading: once as many new rows of mine have landed
    /// as taps are pending, those rows' own delivery state takes over.
    public mutating func observe(_ rows: [ChatRow]) {
        guard expected > 0 else { return }
        if Self.ownLocalRowIDs(rows).subtracting(baseline).count >= expected { self = Self() }
    }

    /// The send never reached the SDK (refused, or its text went back to
    /// the composer): it will draw no row of its own.
    public mutating func abandoned() {
        expected = max(0, expected - 1)
        if expected == 0 { baseline = [] }
    }

    static func ownLocalRowIDs(_ rows: [ChatRow]) -> Set<String> {
        var ids = Set<String>()
        for row in rows where row.item.isOwn && row.item.isLocalEcho && row.item.kind.isEventContent {
            ids.insert(row.item.id)
        }
        return ids
    }
}
