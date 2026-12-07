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

#if os(iOS)
import AVFoundation
import UIKit

public enum VoiceNoteCaptureStop: Sendable {
    case timeout, audioInterruption
}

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
    private let policy: VoiceNoteRecordingPolicy
    private let onCaptureStop: @MainActor (VoiceNoteCaptureStop) -> Void
    private let session = AVAudioSession.sharedInstance()
    private var previousCategory: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?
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
        try session.setCategory(.record, mode: .measurement, options: [])
        try session.setActive(true)
        let file: VoiceNoteFile
        switch policy {
        case .composer: file = try VoiceNoteFile(extension: "caf")
        case let .capture(url): file = VoiceNoteFile(captureURL: url)
        }
        let recorder = try AVAudioRecorder(url: file.url, settings: VoiceNoteAudio.captureSettings)
        recorder.delegate = self
        recorder.isMeteringEnabled = true
        if case .capture = policy {
            guard recorder.prepareToRecord() else { throw VoiceNoteAudioError.invalidAudio }
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication,
                                                   .posixPermissions: 0o600], ofItemAtPath: file.url.path)
        }
        guard recorder.record(forDuration: Double(policy.maximumMilliseconds) / 1000) else {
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
        if let (category, mode, options) = previousCategory {
            previousCategory = nil
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            try? session.setCategory(category, mode: mode, options: options)
        }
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
