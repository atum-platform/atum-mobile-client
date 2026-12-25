import AtumChat
import Foundation

public enum VoiceNoteRecordingPolicy: Sendable {
    case composer
    case capture(url: URL)

    public var maximumMilliseconds: Int {
        switch self {
        case .composer: VoiceNoteFormat.maximumMilliseconds
        case .capture: VoiceCaptureFormat.maximumMilliseconds
        }
    }

    public var stopsOnBackground: Bool {
        if case .composer = self { return true }
        return false
    }
}

/// One candidate `AVAudioSession` configuration for voice capture activation.
public struct CaptureAudioSessionStep: Equatable, Sendable {
    public enum Category: String, Equatable, Sendable {
        case record
        case playAndRecord
    }

    public let label: String
    public let category: Category
    public let mixWithOthers: Bool
    public let allowBluetoothHFP: Bool

    public init(label: String, category: Category, mixWithOthers: Bool, allowBluetoothHFP: Bool) {
        self.label = label
        self.category = category
        self.mixWithOthers = mixWithOthers
        self.allowBluetoothHFP = allowBluetoothHFP
    }
}

/// Ordered `AVAudioSession` activation policy for Action Button / Control / Shortcut
/// / Hero voice capture (`REQ-ACTION-BUTTON-LOCKED-SAVE-01`).
///
/// On iOS, `AVAudioSession.Category.record` is unconditionally non-mixable: calling
/// `setActive(true)` while `applicationState == .background` (locked screen or
/// unlocked with another app in front) fails with `NSOSStatusErrorDomain 560557684`
/// (`'!int'`, `AVAudioSession.ErrorCode.cannotInterruptOthers`). Starting with
/// mixable `.playAndRecord` (`[.mixWithOthers, .allowBluetoothHFP]`) allows
/// background and lock-screen capture to activate without interrupting other audio,
/// while foreground capture prefers exclusive `.record` first and falls back to
/// mixable `.playAndRecord` on any transition race.
public enum CaptureAudioSessionPolicy {
    public static func steps(isBackground: Bool) -> [CaptureAudioSessionStep] {
        if isBackground {
            return [
                CaptureAudioSessionStep(label: "audio_session_bg_play_and_record_hfp",
                                        category: .playAndRecord, mixWithOthers: true, allowBluetoothHFP: true),
                CaptureAudioSessionStep(label: "audio_session_bg_play_and_record",
                                        category: .playAndRecord, mixWithOthers: true, allowBluetoothHFP: false),
                CaptureAudioSessionStep(label: "audio_session_bg_record_fallback",
                                        category: .record, mixWithOthers: false, allowBluetoothHFP: false),
            ]
        }
        return [
            CaptureAudioSessionStep(label: "audio_session_fg_record_hfp",
                                    category: .record, mixWithOthers: false, allowBluetoothHFP: true),
            CaptureAudioSessionStep(label: "audio_session_fg_play_and_record_hfp",
                                    category: .playAndRecord, mixWithOthers: true, allowBluetoothHFP: true),
            CaptureAudioSessionStep(label: "audio_session_fg_play_and_record",
                                    category: .playAndRecord, mixWithOthers: true, allowBluetoothHFP: false),
            CaptureAudioSessionStep(label: "audio_session_fg_record_fallback",
                                    category: .record, mixWithOthers: false, allowBluetoothHFP: false),
        ]
    }

    @discardableResult
    public static func activate(
        isBackground: Bool,
        apply: (CaptureAudioSessionStep) throws -> Void,
        onFailure: (CaptureAudioSessionStep, any Error) -> Void = { _, _ in }
    ) throws -> CaptureAudioSessionStep {
        var lastError: (any Error)?
        for step in steps(isBackground: isBackground) {
            do {
                try apply(step)
                return step
            } catch {
                onFailure(step, error)
                lastError = error
            }
        }
        throw lastError ?? VoiceNoteAudioError.invalidAudio
    }
}

#if os(iOS)
import AVFoundation
import OSLog
import UIKit

public enum VoiceNoteCaptureStop: Sendable {
    case timeout, audioInterruption
}

@available(macOS 14.0, *)
public extension VoiceNoteEngine {
    /// iOS permission is app-wide. This recorder is the distinct voice-note
    /// purpose, with a local preview and no Speech framework or network input.
    convenience init(canStart: @escaping @MainActor () -> Bool, send: @escaping Send) {
        self.init(policy: .composer, canStart: canStart, onCaptureStop: { _ in }, send: send)
    }

    convenience init(policy: VoiceNoteRecordingPolicy,
                     canStart: @escaping @MainActor () -> Bool,
                     onCaptureStop: @escaping @MainActor (VoiceNoteCaptureStop) -> Void,
                     send: @escaping Send) {
        self.init(recorder: AVVoiceNoteRecorder(policy: policy, onCaptureStop: onCaptureStop),
                  canStart: canStart, send: send)
    }
}

@MainActor
private final class AVVoiceNoteRecorder: NSObject, VoiceNoteRecording, AVAudioRecorderDelegate {
    private static let logger = Logger(subsystem: "com.atum.mobile", category: "capture")
    private let policy: VoiceNoteRecordingPolicy
    private let onCaptureStop: @MainActor (VoiceNoteCaptureStop) -> Void
    private let session = AVAudioSession.sharedInstance()
    private var previousCategory: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?
    private var audioSessionActivated = false
    private var recorder: AVAudioRecorder?
    private var capture: VoiceNoteFile?
    private var update: (@MainActor (VoiceNoteCaptureUpdate) -> Void)?
    private var meterTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    init(policy: VoiceNoteRecordingPolicy, onCaptureStop: @escaping @MainActor (VoiceNoteCaptureStop) -> Void) {
        self.policy = policy
        self.onCaptureStop = onCaptureStop
    }

    func requestPermission() async -> Bool {
        switch policy {
        case .composer: await AVAudioApplication.requestRecordPermission()
        case .capture: AVAudioApplication.shared.recordPermission == .granted
        }
    }

    func start(update: @escaping @MainActor (VoiceNoteCaptureUpdate) -> Void) throws {
        previousCategory = (session.category, session.mode, session.categoryOptions)
        do {
            try configureAndActivateAudioSession()
            let file: VoiceNoteFile
            switch policy {
            case .composer: file = try VoiceNoteFile(extension: "caf")
            case let .capture(url): file = VoiceNoteFile(captureURL: url)
            }
            let recorder: AVAudioRecorder
            do {
                recorder = try AVAudioRecorder(url: file.url, settings: VoiceNoteAudio.captureSettings)
            } catch {
                logCaptureFailure("recorder_init", error: error)
                throw error
            }
            recorder.delegate = self
            recorder.isMeteringEnabled = true
            if case .capture = policy {
                guard recorder.prepareToRecord() else {
                    logCaptureFailure("prepare_to_record", error: VoiceNoteAudioError.invalidAudio)
                    throw VoiceNoteAudioError.invalidAudio
                }
                do {
                    try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication,
                                                           .posixPermissions: 0o600], ofItemAtPath: file.url.path)
                } catch {
                    logCaptureFailure("file_attributes", error: error)
                    throw error
                }
            }
            guard recorder.record(forDuration: Double(policy.maximumMilliseconds) / 1000) else {
                logCaptureFailure("record_start", error: VoiceNoteAudioError.invalidAudio)
                throw VoiceNoteAudioError.invalidAudio
            }
            self.recorder = recorder
            capture = file
            self.update = update
            observeRecording(ObjectIdentifier(recorder))
            meterTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(VoiceNoteAudio.meterMilliseconds))
                    guard !Task.isCancelled, let self else { return }
                    self.sample()
                }
            }
        } catch {
            restoreAudioSession()
            throw error
        }
    }

    private func configureAndActivateAudioSession() throws {
        switch policy {
        case .composer:
            try session.setCategory(.record, mode: .measurement, options: [])
            try session.setActive(true)
            audioSessionActivated = true
        case .capture:
            let isBackground = UIApplication.shared.applicationState == .background
            try CaptureAudioSessionPolicy.activate(
                isBackground: isBackground,
                apply: { step in
                    let category: AVAudioSession.Category = step.category == .playAndRecord ? .playAndRecord : .record
                    var options: AVAudioSession.CategoryOptions = []
                    if step.mixWithOthers { options.insert(.mixWithOthers) }
                    if step.allowBluetoothHFP { options.insert(.allowBluetoothHFP) }
                    try session.setCategory(category, mode: .default, options: options)
                    try session.setActive(true)
                    audioSessionActivated = true
                },
                onFailure: { step, error in
                    logCaptureFailure(step.label, error: error)
                }
            )
        }
    }

    private func restoreAudioSession() {
        let wasActivated = audioSessionActivated
        audioSessionActivated = false
        if let (category, mode, options) = previousCategory {
            previousCategory = nil
            if wasActivated {
                try? session.setActive(false, options: .notifyOthersOnDeactivation)
            }
            try? session.setCategory(category, mode: mode, options: options)
        }
    }

    private func logCaptureFailure(_ stage: String, error: any Error) {
        guard case .capture = policy else { return }
        let nsError = error as NSError
        let appState = UIApplication.shared.applicationState.rawValue
        let protectedData = UIApplication.shared.isProtectedDataAvailable
        Self.logger.error(
            "AVVoiceNoteRecorder.start failed stage=\(stage, privacy: .public) domain=\(nsError.domain, privacy: .public) code=\(nsError.code, privacy: .public) appState=\(appState, privacy: .public) protectedData=\(protectedData, privacy: .public)"
        )
    }

    func stop() {
        guard let capture, let update else { return }
        update(.stopped(capture))
    }

    func cancel() {
        meterTask?.cancel()
        meterTask = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        recorder?.delegate = nil
        recorder?.stop()
        recorder = nil
        capture = nil
        update = nil
        restoreAudioSession()
    }

    private func sample() {
        guard let recorder, recorder.isRecording else { return }
        recorder.updateMeters()
        let amplitude = pow(10, Double(recorder.peakPower(forChannel: 0)) / 20)
        let peak = UInt16(min(128, max(0, Int((amplitude * 128).rounded())))) * 8
        let elapsed = min(Int((recorder.currentTime * 1000).rounded()), policy.maximumMilliseconds)
        update?(.meter(milliseconds: elapsed, peak: peak))
    }

    private func fail() {
        update?(.failed)
    }

    private func observeRecording(_ identity: ObjectIdentifier) {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification,
                                            object: session, queue: nil) { [weak self] note in
            guard note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                    == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor in self?.finished(identity, success: false, captureTrigger: .audioInterruption) }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification,
                                            object: session, queue: nil) { [weak self] note in
            guard note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                    == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            Task { @MainActor in self?.finished(identity, success: false, captureTrigger: .audioInterruption) }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification,
                                            object: session, queue: nil) { [weak self] _ in
            Task { @MainActor in self?.finished(identity, success: false, captureTrigger: .audioInterruption) }
        })
        if policy.stopsOnBackground {
            observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                                object: nil, queue: nil) { [weak self] _ in
                Task { @MainActor in self?.finished(identity, success: true, captureTrigger: .audioInterruption) }
            })
        }
    }

    private func finished(_ identity: ObjectIdentifier, success: Bool, captureTrigger: VoiceNoteCaptureStop) {
        guard let recorder, ObjectIdentifier(recorder) == identity else { return }
        if case .capture = policy {
            onCaptureStop(captureTrigger)
            return
        }
        if success { stop() } else { fail() }
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        let identity = ObjectIdentifier(recorder)
        Task { @MainActor [weak self] in
            self?.finished(identity, success: flag, captureTrigger: flag ? .timeout : .audioInterruption)
        }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: (any Error)?) {
        let identity = ObjectIdentifier(recorder)
        Task { @MainActor [weak self] in
            self?.finished(identity, success: false, captureTrigger: .audioInterruption)
        }
    }
}
#endif
