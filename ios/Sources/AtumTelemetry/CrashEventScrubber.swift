import Foundation

/// A plain-value crash event. The app maps Sentry's `Event` into this shape,
/// scrubs it here, and maps the result back. Keeping the rules independent of
/// the vendor types makes every sanitization decision unit-testable.
public struct ScrubbableCrashEvent: Equatable, Sendable {
    public struct Frame: Equatable, Sendable {
        public var fileName: String?
        public var package: String?
        public var contextLine: String?

        public init(fileName: String? = nil, package: String? = nil, contextLine: String? = nil) {
            self.fileName = fileName
            self.package = package
            self.contextLine = contextLine
        }
    }

    public struct Mechanism: Equatable, Sendable {
        public var type: String?
        /// Only whether vendor data is present; its free-form contents never
        /// leave the phone, so the scrubber does not need to carry them.
        public var hasData: Bool

        public init(type: String? = nil, hasData: Bool = false) {
            self.type = type
            self.hasData = hasData
        }
    }

    public struct Exception: Equatable, Sendable {
        public var type: String?
        public var value: String?
        public var mechanism: Mechanism?
        public var frames: [Frame]?

        public init(type: String? = nil, value: String? = nil,
                    mechanism: Mechanism? = nil, frames: [Frame]? = nil) {
            self.type = type
            self.value = value
            self.mechanism = mechanism
            self.frames = frames
        }
    }

    public struct Thread: Equatable, Sendable {
        public var name: String?
        public var frames: [Frame]?

        public init(name: String? = nil, frames: [Frame]? = nil) {
            self.name = name
            self.frames = frames
        }
    }

    public struct DebugImage: Equatable, Sendable {
        public var codeFile: String?

        public init(codeFile: String? = nil) {
            self.codeFile = codeFile
        }
    }

    public var message: String?
    public var hasUser: Bool
    public var hasRequest: Bool
    /// How many breadcrumbs the event carries. After scrubbing it is the
    /// number of `breadcrumbs` that passed the allow-list; zero removes them.
    public var breadcrumbCount: Int
    /// The event's breadcrumbs as plain values, re-checked against
    /// `DiagnosticBreadcrumbPolicy` when the event leaves the phone.
    public var breadcrumbs: [DiagnosticBreadcrumb.Raw]
    public var extraKeyCount: Int
    public var transaction: String?
    public var tags: [String: String]
    public var exceptions: [Exception]
    public var threads: [Thread]
    public var debugImages: [DebugImage]
    /// The event's `contexts` (`os`, `device`, `app`, ...) as plain scalars.
    /// Only `DiagnosticContextPolicy`'s technical fields survive scrubbing.
    public var contexts: [String: [String: ContextValue]]

    public enum ContextValue: Equatable, Sendable {
        case string(String)
        case int(Int64)
        case double(Double)
        case bool(Bool)
    }

    public init(message: String? = nil, hasUser: Bool = false, hasRequest: Bool = false,
                breadcrumbCount: Int = 0, breadcrumbs: [DiagnosticBreadcrumb.Raw] = [],
                extraKeyCount: Int = 0, transaction: String? = nil,
                tags: [String: String] = [:], exceptions: [Exception] = [],
                threads: [Thread] = [], debugImages: [DebugImage] = [],
                contexts: [String: [String: ContextValue]] = [:]) {
        self.message = message
        self.hasUser = hasUser
        self.hasRequest = hasRequest
        self.breadcrumbCount = breadcrumbCount
        self.breadcrumbs = breadcrumbs
        self.extraKeyCount = extraKeyCount
        self.transaction = transaction
        self.tags = tags
        self.exceptions = exceptions
        self.threads = threads
        self.debugImages = debugImages
        self.contexts = contexts
    }
}

/// Removes everything that could carry content or identity from a crash event.
/// This is a denylist of fields, so the input shape is deliberately closed: no
/// vendor field can bypass it without adding a new field here first.
/// Breadcrumbs and tags are the exception: they are kept only through their
/// allow-lists (`DiagnosticBreadcrumbPolicy`, `DiagnosticTags`).
public enum CrashEventScrubber {
    /// Mechanisms whose exception value the SDK writes itself from numbers
    /// (an app hang's duration, a MetricKit diagnostic's counters, a watchdog
    /// termination's fixed sentence). Their value is kept when it passes
    /// `sdkDiagnosticValue`; every other exception value becomes its type.
    public static let sdkDiagnosticMechanisms: Set<String> = [
        "AppHang", "watchdog_termination",
        "mx_hang_diagnostic", "mx_cpu_exception", "mx_disk_write_exception", "MXCrashDiagnostic"
    ]

    public static func scrub(_ event: ScrubbableCrashEvent) -> ScrubbableCrashEvent {
        var clean = event
        clean.message = nil
        clean.hasUser = false
        clean.hasRequest = false
        clean.breadcrumbs = event.breadcrumbs.compactMap(DiagnosticBreadcrumbPolicy.sanitize)
        clean.breadcrumbCount = clean.breadcrumbs.count
        clean.extraKeyCount = 0
        clean.transaction = nil
        clean.tags = DiagnosticTags.sanitize(event.tags)
        clean.contexts = DiagnosticContextPolicy.sanitize(event.contexts)
        clean.exceptions = event.exceptions.map { exception in
            var cleanException = exception
            // The SDK copies an uncaught exception's own name into `type`;
            // only known system names survive (`exceptionType`).
            cleanException.type = exception.type.map(exceptionType)
            cleanException.value = cleanException.type
            if let mechanism = exception.mechanism?.type, sdkDiagnosticMechanisms.contains(mechanism),
               let value = exception.value, sdkDiagnosticValue(value) {
                cleanException.value = value
            }
            if let mechanism = exception.mechanism {
                cleanException.mechanism = ScrubbableCrashEvent.Mechanism(
                    type: mechanism.type.map { DiagnosticBreadcrumbPolicy.token($0.lowercased()) == nil ? "generic" : $0 },
                    hasData: false)
            }
            cleanException.frames = exception.frames?.map(sanitize)
            return cleanException
        }
        clean.threads = event.threads.map { thread in
            var cleanThread = thread
            cleanThread.name = nil
            cleanThread.frames = thread.frames?.map(sanitize)
            return cleanThread
        }
        clean.debugImages = event.debugImages.map { image in
            var cleanImage = image
            if let codeFile = image.codeFile {
                cleanImage.codeFile = TelemetrySanitizer.fileName(codeFile)
            }
            return cleanImage
        }
        return clean
    }

    /// Exception names the platform or the SDK writes. Anything else (an
    /// app-defined NSException name, a Swift error type) becomes `Exception`.
    public static let knownExceptionTypes: Set<String> = [
        "Exception", "NSException", "C++ Exception", "Unknown Exception",
        "NSInvalidArgumentException", "NSRangeException", "NSInternalInconsistencyException",
        "NSGenericException", "NSMallocException", "NSObjectInaccessibleException",
        "NSObjectNotAvailableException", "NSDestinationInvalidException", "NSPortTimeoutException",
        "NSInvalidSendPortException", "NSInvalidReceivePortException", "NSPortSendException",
        "NSPortReceiveException", "NSFileHandleOperationException", "NSInvalidArchiveOperationException",
        "NSInvalidUnarchiveOperationException", "NSUndefinedKeyException", "NSCharacterConversionException",
        "NSParseErrorException", "NSInconsistentArchiveException", "NSDecimalNumberOverflowException",
        "NSDecimalNumberUnderflowException", "NSDecimalNumberDivideByZeroException",
        "NSDecimalNumberExactnessException", "CALayerInvalidGeometry", "UIViewControllerHierarchyInconsistency",
        "NSUnknownKeyException",
        "App Hanging", "App Hang Fully Blocked", "App Hang Non Fully Blocked",
        "Fatal App Hang Fully Blocked", "Fatal App Hang Non Fully Blocked",
        "WatchdogTermination",
        "MXCPUException", "MXDiskWriteException", "MXHangDiagnostic", "MXCrashDiagnostic"
    ]

    /// Mach exception names exactly as SentryCrash writes them
    /// (`SentryCrashMach.c`, `sentrycrashmach_exceptionName`, 9.31.0).
    public static let machExceptionNames: Set<String> = [
        "EXC_BAD_ACCESS", "EXC_BAD_INSTRUCTION", "EXC_ARITHMETIC", "EXC_EMULATION", "EXC_SOFTWARE",
        "EXC_BREAKPOINT", "EXC_SYSCALL", "EXC_MACH_SYSCALL", "EXC_RPC_ALERT", "EXC_CRASH",
        "EXC_ARM_DA_ALIGN", "EXC_ARM_DA_DEBUG", "EXC_ARM_SP_ALIGN", "EXC_ARM_SWP", "EXC_ARM_PAC_FAIL"
    ]

    /// Signal names exactly as SentryCrash writes them
    /// (`SentryCrashSignalInfo.c`, 9.31.0).
    public static let signalNames: Set<String> = [
        "SIGABRT", "SIGBUS", "SIGFPE", "SIGILL", "SIGKILL", "SIGPIPE", "SIGSEGV", "SIGSYS",
        "SIGTERM", "SIGTRAP"
    ]

    /// Known NSException/SDK names, SentryCrash's Mach exception and signal
    /// names; anything else becomes `Exception`.
    public static func exceptionType(_ type: String) -> String {
        knownExceptionTypes.contains(type) || machExceptionNames.contains(type) || signalNames.contains(type)
            ? type : "Exception"
    }

    /// ASCII letters, digits, spaces and `. , : ( ) _ - %`, at most 200
    /// characters: SDK sentences such as "App hanging for 3.2 seconds." or
    /// "MXHangDiagnostic hangDuration:4 sec". No IDs, paths or URLs fit.
    static func sdkDiagnosticValue(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 200 else { return false }
        return value.utf8.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: " "), UInt8(ascii: "."),
                 UInt8(ascii: ","), UInt8(ascii: ":"), UInt8(ascii: "("), UInt8(ascii: ")"),
                 UInt8(ascii: "_"), UInt8(ascii: "-"), UInt8(ascii: "%"):
                true
            default:
                false
            }
        }
    }

    /// One frame's rule, for stack traces outside exceptions and threads
    /// (an event's top-level `stacktrace`).
    public static func scrubFrame(_ frame: ScrubbableCrashEvent.Frame) -> ScrubbableCrashEvent.Frame {
        sanitize(frame)
    }

    private static func sanitize(_ frame: ScrubbableCrashEvent.Frame) -> ScrubbableCrashEvent.Frame {
        var clean = frame
        if let fileName = frame.fileName {
            clean.fileName = TelemetrySanitizer.fileName(fileName)
        }
        clean.package = nil
        clean.contextLine = nil
        return clean
    }
}

/// The technical fields an event's `contexts` may keep. Everything else is
/// removed: the app context's `device_app_hash` (derived from the vendor
/// identifier) and `app_id`, the device's locale and screen size, the OS
/// kernel and jailbreak flag, culture, runtime and any context the SDK copies
/// from an uncaught exception's `userInfo`.
public enum DiagnosticContextPolicy {
    public static let allowedFields: [String: Set<String>] = [
        "os": ["name", "version", "build"],
        "device": ["family", "model", "model_id", "arch", "simulator", "memory_size", "free_memory",
                   "usable_memory", "app_memory", "thermal_state", "low_memory", "processor_count",
                   "connection_type"],
        "app": ["app_version", "app_build", "build_type", "in_foreground"]
    ]

    public static func sanitize(_ contexts: [String: [String: ScrubbableCrashEvent.ContextValue]])
        -> [String: [String: ScrubbableCrashEvent.ContextValue]] {
        var clean: [String: [String: ScrubbableCrashEvent.ContextValue]] = [:]
        for (name, fields) in contexts {
            guard let allowed = allowedFields[name] else { continue }
            var kept: [String: ScrubbableCrashEvent.ContextValue] = [:]
            for (key, value) in fields where allowed.contains(key) {
                if case let .string(text) = value, !safeString(text) { continue }
                kept[key] = value
            }
            if !kept.isEmpty { clean[name] = kept }
        }
        return clean
    }

    /// Short ASCII technical strings (`iOS`, `26.2`, `23C55`, `iPhone17,1`,
    /// `arm64e`, `nominal`). No spaces beyond single words, no paths or IDs.
    static func safeString(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 40 else { return false }
        return value.utf8.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "."), UInt8(ascii: ","),
                 UInt8(ascii: "_"), UInt8(ascii: "-"), UInt8(ascii: " "):
                true
            default:
                false
            }
        }
    }
}
