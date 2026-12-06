import AtumChat

/// Settings › Connections › AI plans' master switch, "Let assistants use your
/// connected AI plans" (`REQ-WORK-CONSENT-UX-01` blueprint §2.3 Flow 3, §4.1).
///
/// The switch only ever shows a server record: while the first read is in
/// flight it shows no value (never a false Off), a failed read or write keeps
/// the last record and says so, and a write's own receipt is the only thing
/// that moves it. Requests carry an order so a slower, older answer never
/// replaces a newer one.
public struct WorkAccountConsentSetting: Equatable, Sendable {
    public enum Failure: Equatable, Sendable {
        /// The read failed: "Couldn't check AI plan settings — Try again".
        case read
        /// A write failed: "Couldn't reach Atum — try again"; the switch keeps its record.
        case write
    }

    /// The last record the server returned (read or write receipt).
    public private(set) var record: WorkAccountConsentRecord?
    public private(set) var isReading = false
    /// A write in flight: its order and whether it turns consent on.
    public struct Write: Equatable, Sendable {
        public let order: Int
        public let on: Bool
    }

    public private(set) var writing: Write?
    public private(set) var failure: Failure?
    private var readOrder = 0

    public init(record: WorkAccountConsentRecord? = nil) {
        self.record = record
    }

    /// The switch's value: nil while nothing is known (no switch is drawn then).
    public var isOn: Bool? {
        if let writing { return writing.on }
        return record.map { $0.state == .on }
    }

    /// The switch takes a tap only with a known record and nothing in flight.
    public var acceptsToggle: Bool { record != nil && writing == nil && !isReading }

    /// A plan the owner paused individually while consent is on: its row offers Resume.
    public func isPaused(_ plan: WorkAccountConsentRecord.Plan) -> Bool {
        record?.state == .on && record?.pausedPlans.contains(plan) == true
    }

    /// §4.1 Empty: never ask about AI plans with no plan connected and
    /// consent off. Shown once a plan is ready, or when consent is (or was) on.
    public func showsSwitch(hasReadyPlan: Bool) -> Bool {
        hasReadyPlan || record?.state == .on || record?.grantedAt != nil
    }

    /// A read starts. The last record stays on screen meanwhile.
    public mutating func beginRead(order: Int) {
        readOrder = order
        isReading = true
    }

    /// A read's answer, nil when it failed. An older read than the latest is
    /// dropped, and a read never overrides a write in flight.
    public mutating func finishRead(_ answer: WorkAccountConsentRecord?, order: Int) {
        guard order == readOrder else { return }
        isReading = false
        guard writing == nil else { return }
        if let answer {
            record = answer
            failure = nil
        } else {
            failure = .read
        }
    }

    /// A write starts unless one is in flight or nothing is known yet.
    public mutating func beginWrite(on: Bool, order: Int) -> Bool {
        guard record != nil, writing == nil else { return false }
        writing = Write(order: order, on: on)
        failure = nil
        return true
    }

    /// A write's receipt, nil when it failed: the record stays as it was.
    public mutating func finishWrite(_ receipt: WorkAccountConsentRecord?, order: Int) {
        guard writing?.order == order else { return }
        writing = nil
        if let receipt {
            record = receipt
            failure = nil
        } else {
            failure = .write
        }
    }
}

public extension AccountPlan {
    /// The consent API's plan for this registry plan (`workRelayID` is the registry ID).
    var consentPlan: WorkAccountConsentRecord.Plan? { .init(workRelayID: rawValue) }
}
