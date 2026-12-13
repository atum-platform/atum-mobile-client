import Foundation

// RD-4: what the root accessory and the mark's badge may say about voice
// recordings, projected from the owner-bound `VoiceCaptureSettingsState` the
// Recordings page already draws. Pure: it reads, never sends, deletes or
// consents, and adds no state of its own. Waiting, action needed, upload,
// network confirmation and reported processing stay separate cases; a result
// the phone is not told about stays unknown and is never shown as processing.

/// One send attempt of one recording (A7). Delivery's upload hook (after
/// #185, `CaptureIntakeClient.perform`) names the attempt it is measuring.
struct CaptureUploadAttempt: Hashable, Sendable {
    let recordingID: UUID
    let attempt: Int
}

/// Bytes the phone measured for one attempt.
struct CaptureUploadMeasurement: Equatable, Sendable {
    let attempt: CaptureUploadAttempt
    let sentBytes: Int64
    let totalBytes: Int64

    /// 0...1, or nil when the numbers can't be a real fraction.
    var fraction: Double? {
        guard totalBytes > 0, sentBytes >= 0, sentBytes <= totalBytes else { return nil }
        return Double(sentBytes) / Double(totalBytes)
    }
}

/// The mark's badge input (D7): waiting count and the upload ring, never processing.
struct CaptureMarkBadge: Equatable, Sendable {
    /// Saved on this iPhone and not sent yet (held recordings excluded).
    var waiting = 0
    /// Held recordings that need the person.
    var needsAction = 0
    /// Only for the attempt being measured right now.
    var uploadFraction: Double?

    static let none = CaptureMarkBadge()
}

enum CaptureTransferStatus: Equatable, Sendable {
    /// What a reported job says about a delivered recording.
    enum Result: Equatable, Sendable {
        /// The phone is not told (or has no report yet): unknown, never "processing".
        case notReported
        case processed, failed, needsConfirmation
        /// Stopped or cancelled.
        case ended
    }

    /// Held recordings: too large, chat changed, consent needed, unrecoverable.
    case actionNeeded(Int)
    /// Routed jobs waiting for the person's OK.
    case needsConfirmation(Int)
    /// Recordings uploading now; a fraction only for the one measured attempt.
    case uploading(count: Int, fraction: Double?)
    /// Sent, acknowledgement lost: delivery is checking the room before any resend.
    case confirming(Int)
    /// Saved on this iPhone, not sent yet (including ones that will retry).
    case waiting(count: Int, recovered: Int)
    /// The assistant reported it is working on the latest delivery.
    case processing(acknowledgedAt: Date)
    /// The latest delivery, briefly, with what (if anything) was reported.
    case delivered(assistantUserID: String?, result: Result, at: Date)

    /// How long "Delivered" stays up after the homeserver's acknowledgement.
    static let deliveredWindow: TimeInterval = 15
    /// How long after acknowledgement a reported "in progress" is still
    /// believed; an older one is a stale poll, not a fact.
    static let processingWindow: TimeInterval = 15 * 60

    /// The single most urgent thing to say, or nil when there is nothing
    /// (also when nobody is signed in or the recordings can't be read).
    /// `liveAttempt` is the attempt delivery is uploading right now and
    /// `measurement` the bytes measured for an attempt: a fraction is drawn
    /// only when both name the same attempt of the only recording sending.
    static func project(_ state: VoiceCaptureSettingsState, now: Date,
                        cancelled: Set<UUID> = [],
                        liveAttempt: CaptureUploadAttempt? = nil,
                        measurement: CaptureUploadMeasurement? = nil) -> CaptureTransferStatus? {
        guard state.signedIn, state.access != .locked else { return nil }
        if !state.held.isEmpty { return .actionNeeded(state.held.count) }
        if state.access == .live, !state.confirmations.isEmpty {
            return .needsConfirmation(state.confirmations.count)
        }
        let sending = state.recordings.filter { $0.delivery == .sending }
        if !sending.isEmpty {
            return .uploading(count: sending.count,
                              fraction: fraction(sending: sending, liveAttempt: liveAttempt, measurement: measurement))
        }
        let checking = state.recordings.filter { $0.delivery == .checking }.count
        if checking > 0 { return .confirming(checking) }
        let waiting = state.recordings.filter(\.isWaiting)
        if !waiting.isEmpty {
            return .waiting(count: waiting.count, recovered: waiting.filter(\.recovered).count)
        }
        return latestDelivery(state.recordings, now: now, cancelled: cancelled)
    }

    /// The mark's badge from the same state.
    static func badge(_ state: VoiceCaptureSettingsState,
                      liveAttempt: CaptureUploadAttempt? = nil,
                      measurement: CaptureUploadMeasurement? = nil) -> CaptureMarkBadge {
        guard state.signedIn, state.access != .locked else { return .none }
        let sending = state.recordings.filter { $0.delivery == .sending }
        return CaptureMarkBadge(waiting: state.recordings.filter(\.isWaiting).count,
                                needsAction: state.held.count,
                                uploadFraction: fraction(sending: sending, liveAttempt: liveAttempt,
                                                         measurement: measurement))
    }

    /// When this status stops being shown on its own (a brief report).
    var expiresAt: Date? {
        switch self {
        case let .processing(at): at.addingTimeInterval(Self.processingWindow)
        case let .delivered(_, _, at): at.addingTimeInterval(Self.deliveredWindow)
        default: nil
        }
    }

    private static func fraction(sending: [VoiceCaptureSettingsState.Recording],
                                 liveAttempt: CaptureUploadAttempt?,
                                 measurement: CaptureUploadMeasurement?) -> Double? {
        guard sending.count == 1, let liveAttempt, let measurement,
              measurement.attempt == liveAttempt, liveAttempt.recordingID == sending[0].id else { return nil }
        return measurement.fraction
    }

    /// The most recently acknowledged delivery, while it is recent enough to
    /// be news. A delivery without a recorded acknowledgement time is never
    /// shown: its age is unknown.
    private static func latestDelivery(_ recordings: [VoiceCaptureSettingsState.Recording],
                                       now: Date, cancelled: Set<UUID>) -> CaptureTransferStatus? {
        var latest: (row: VoiceCaptureSettingsState.Recording, at: Date)?
        for row in recordings {
            guard case let .delivered(at?) = row.delivery, at <= now else { continue }
            if latest.map({ at > $0.at }) ?? true { latest = (row, at) }
        }
        guard let (row, at) = latest else { return nil }
        // A confirmed cancellation can arrive before the next status poll.
        // A stop request alone is not a cancellation.
        guard !cancelled.contains(row.id) else { return nil }
        let age = now.timeIntervalSince(at)
        if row.processing == .inProgress {
            return age < processingWindow ? .processing(acknowledgedAt: at) : nil
        }
        guard age < deliveredWindow else { return nil }
        return .delivered(assistantUserID: row.assistantUserID, result: Result(row.processing), at: at)
    }
}

extension CaptureTransferStatus.Result {
    /// Nil (not acknowledged, or no report) is unknown, like `.notReported`.
    init(_ processing: VoiceCaptureSettingsState.Recording.Processing?) {
        switch processing {
        case nil, .notReported?, .inProgress?: self = .notReported
        case .done?: self = .processed
        case .failed?: self = .failed
        case .needsConfirmation?: self = .needsConfirmation
        case .stopped?, .cancelled?: self = .ended
        }
    }
}

private extension VoiceCaptureSettingsState.Recording {
    /// Saved whole on this iPhone and not sent yet. Still-encoding and held
    /// recordings are not waiting.
    var isWaiting: Bool {
        switch delivery {
        case .onPhone, .retrying: true
        case .saving, .sending, .checking, .delivered, .held: false
        }
    }
}
