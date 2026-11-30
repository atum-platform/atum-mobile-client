#if os(iOS)
import AtumChat
import AVFoundation
import UIKit

public extension VoiceNoteEngine {
    /// iOS permission is app-wide. This recorder is the distinct voice-note
    /// purpose, with a local preview and no Speech framework or network input.
    convenience init(canStart: @escaping @MainActor () -> Bool, enqueue: @escaping Send) {
        self.init(recorder: AVVoiceNoteRecorder(), canStart: canStart, enqueue: enqueue)
    }
}

@MainActor
private final class AVVoiceNoteRecorder: NSObject, VoiceNoteRecording, AVAudioRecorderDelegate {
    private let session = AVAudioSession.sharedInstance()
    private var previousCategory: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?
    private var recorder: AVAudioRecorder?
    private var capture: VoiceNoteFile?
    private var update: (@MainActor (VoiceNoteCaptureUpdate) -> Void)?
    private var meterTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    func start(update: @escaping @MainActor (VoiceNoteCaptureUpdate) -> Void) throws {
        previousCategory = (session.category, session.mode, session.categoryOptions)
        do {
            try session.setCategory(.record, mode: .measurement, options: [])
            try session.setActive(true)
            let file = VoiceNoteFile(extension: "caf")
            let recorder = try AVAudioRecorder(url: file.url, settings: VoiceNoteAudio.captureSettings)
            recorder.delegate = self
            recorder.isMeteringEnabled = true
            guard recorder.record(forDuration: Double(VoiceNoteFormat.maximumMilliseconds) / 1000) else {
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
            cancel()
            throw error
        }
    }

    func stop() {
        guard let capture, let update else { return }
        cancel()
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
        let elapsed = min(Int((recorder.currentTime * 1000).rounded()), VoiceNoteFormat.maximumMilliseconds)
        update?(.meter(milliseconds: elapsed, peak: peak))
    }

    private func fail() {
        let callback = update
        cancel()
        callback?(.failed)
    }

    private func observeRecording(_ identity: ObjectIdentifier) {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification,
                                            object: session, queue: nil) { [weak self] note in
            guard note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                    == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor in self?.finished(identity, success: false) }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification,
                                            object: session, queue: nil) { [weak self] note in
            guard note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                    == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            Task { @MainActor in self?.finished(identity, success: false) }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification,
                                            object: session, queue: nil) { [weak self] _ in
            Task { @MainActor in self?.finished(identity, success: false) }
        })
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                            object: nil, queue: nil) { [weak self] _ in
            Task { @MainActor in self?.finished(identity, success: true) }
        })
    }

    private func finished(_ identity: ObjectIdentifier, success: Bool) {
        guard let recorder, ObjectIdentifier(recorder) == identity else { return }
        if success { stop() } else { fail() }
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        let identity = ObjectIdentifier(recorder)
        Task { @MainActor [weak self] in self?.finished(identity, success: flag) }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: (any Error)?) {
        let identity = ObjectIdentifier(recorder)
        Task { @MainActor [weak self] in self?.finished(identity, success: false) }
    }
}
#endif
