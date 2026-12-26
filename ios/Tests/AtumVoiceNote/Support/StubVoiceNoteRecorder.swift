import Foundation
@testable import AtumVoiceNote

@MainActor
final class StubVoiceNoteRecorder: VoiceNoteRecording {
    var allowed = true
    var startError: (any Error)?
    var onPermission: (() async -> Void)?
    var file: VoiceNoteFile?
    var persistedURL: URL?
    var update: (@MainActor (VoiceNoteCaptureUpdate) -> Void)?
    private(set) var startCount = 0
    private(set) var cancelCount = 0
    private(set) var permissionCount = 0

    init(url: URL? = nil) {
        self.persistedURL = url
    }

    func requestPermission() async -> Bool {
        permissionCount += 1
        await onPermission?()
        return allowed
    }

    func start(update: @escaping @MainActor (VoiceNoteCaptureUpdate) -> Void) throws {
        startCount += 1
        if let startError { throw startError }
        self.update = update
    }

    func stop() {
        let callback = update
        if let persistedURL {
            callback?(.stopped(VoiceNoteFile(captureURL: persistedURL)))
            return
        }
        let capture = file
        cancel()
        if let capture { callback?(.stopped(capture)) }
    }

    func cancel() {
        cancelCount += 1
        file = nil
        update = nil
    }
}
