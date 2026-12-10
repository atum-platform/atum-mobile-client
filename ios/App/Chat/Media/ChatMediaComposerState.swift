import AtumChat
import Foundation
import Observation
import UniformTypeIdentifiers
import UIKit

@MainActor
@Observable
final class ChatMediaComposerState {
    private(set) var items = [StagedChatAttachment]()
    private(set) var refusal: MediaAttachmentRefusal?
    private(set) var uploadLimit = MediaAttachmentPolicy.fallbackUploadLimit
    private var refusalGeneration: UInt64 = 0

    var isPreparing: Bool { items.contains { $0.outgoing == nil } }
    var isFull: Bool { items.count >= MediaAttachmentPolicy.maximumItems }
    var canSend: Bool { !items.isEmpty && !isPreparing }

    func setUploadLimit(_ value: UInt64) {
        uploadLimit = value > 0 ? value : MediaAttachmentPolicy.fallbackUploadLimit
    }

    /// Starts one picker/importer batch. Refusals produced by that batch then
    /// compete by S4 priority until the next explicit user action.
    func beginSelection() { clearRefusal() }

    @discardableResult
    func reserve(_ hint: StagedChatAttachment.Hint, name: String) -> String? {
        guard !isFull else {
            show(.tooMany(limit: MediaAttachmentPolicy.maximumItems))
            return nil
        }
        let id = UUID().uuidString.lowercased()
        items.append(StagedChatAttachment(id: id, hint: hint, displayName: name, state: .preparing))
        return id
    }

    func finishPhoto(id: String, data: Data, filename: String?, type: UTType?) async {
        await finish(id: id) {
            try await AttachmentPreparer.shared.preparePhoto(
                data: data, suggestedFilename: filename, type: type, uploadLimit: uploadLimit
            )
        }
    }

    func finishFile(id: String, url: URL, filename: String? = nil, type: UTType? = nil) async {
        await finish(id: id) {
            try await AttachmentPreparer.shared.prepareFile(
                url: url, uploadLimit: uploadLimit, suggestedFilename: filename, type: type
            )
        }
    }

    private func finishFile(id: String, data: Data, filename: String?, type: UTType?) async {
        await finish(id: id) {
            try await AttachmentPreparer.shared.prepareFile(
                data: data, suggestedFilename: filename, type: type, uploadLimit: uploadLimit
            )
        }
    }

    private func finish(id: String, prepare: () async throws -> OutgoingChatAttachment) async {
        do {
            complete(id: id, outgoing: try await prepare())
        } catch {
            fail(id: id, failure: (error as? AttachmentPreparationFailure) ?? .unreadable)
        }
    }

    /// Returns whether the media action was claimed. Reserve synchronously so
    /// overlapping picker, paste and drop events see the occupied slots.
    ///
    /// REQ-BOT-API-PHOTOS-ONLY-01: `scope` is the room's capability. In a
    /// photos-only chat a file that is not a photo is never staged: a typed
    /// document is refused here, and a bare file URL is refused by the loader
    /// once the file on disk turns out not to be a photo.
    @discardableResult
    func importItemProviders(_ providers: [NSItemProvider], acceptsMedia: Bool = true,
                             scope: MediaAttachmentIntakeScope = .all) -> Bool {
        guard acceptsMedia, scope != .none else { return false }
        var refusedFile = false
        let candidates: [(NSItemProvider, String, StagedChatAttachment.Hint)] = providers.compactMap { provider in
            let classification = MediaAttachmentIntakePolicy.classify(typeIdentifiers: provider.registeredTypeIdentifiers)
            guard scope.admits(classification) else {
                if case .file = classification { refusedFile = true }
                return nil
            }
            return switch classification {
            case let .photo(identifier): (provider, identifier, .photo)
            case let .file(identifier): (provider, identifier, .file)
            case .textOnly, .unsupported: nil
            }
        }
        guard !candidates.isEmpty || refusedFile else { return false }

        beginSelection()
        if refusedFile { show(.photosOnly) }
        guard !candidates.isEmpty else { return true }
        let admitsFiles = scope.admitsFiles
        let batch = MediaAttachmentIntakePolicy.planBatch(incomingCount: candidates.count, existingCount: items.count)
        if batch.refusal != nil { showTooMany() }
        let jobs = candidates.prefix(batch.admittedCount).compactMap {
            provider, identifier, hint -> (String, NSItemProvider, String, StagedChatAttachment.Hint, InitialItemProviderLoad)? in
            let name = provider.suggestedName ?? UTType(identifier)?.localizedDescription ?? ""
            guard let id = reserve(hint, name: name) else { return nil }
            // SwiftUI DropDelegate.performDrop requires each NSItemProvider's
            // initial request to start synchronously before performDrop returns.
            let initial = ItemProviderAttachment.startInitialLoad(
                provider, identifier: identifier, uploadLimit: uploadLimit, admitsFiles: admitsFiles
            )
            return (id, provider, identifier, hint, initial)
        }
        if !jobs.isEmpty {
            Task {
                for (id, provider, identifier, hint, initial) in jobs {
                    await importItemProvider(provider, id: id, identifier: identifier, hint: hint,
                                             initial: initial, admitsFiles: admitsFiles)
                }
            }
        }
        return true
    }

    private func importItemProvider(_ provider: NSItemProvider, id: String, identifier: String,
                                    hint: StagedChatAttachment.Hint, initial: InitialItemProviderLoad,
                                    admitsFiles: Bool) async {
        do {
            let initialResult = try await initial.value()
            guard items.contains(where: { $0.id == id }) else {
                initialResult?.removeTemporaryFile()
                return
            }
            let input: ItemProviderAttachment
            if let initialResult {
                input = initialResult
            } else {
                input = try await ItemProviderAttachment.finishFallbackLoad(
                    provider, identifier: identifier, hint: hint, uploadLimit: uploadLimit
                )
            }
            defer { input.removeTemporaryFile() }
            guard admitsFiles || input.isPhoto else { return fail(id: id, failure: .notAPhoto) }
            guard let index = items.firstIndex(where: { $0.id == id }) else { return }
            switch input {
            case let .photo(data, name, type):
                items[index].hint = .photo
                await finishPhoto(id: id, data: data, filename: name, type: type)
            case let .file(url, name, type):
                items[index].hint = .file
                await finishFile(id: id, url: url, filename: name, type: type)
            case let .fileData(data, name, type):
                await finishFile(id: id, data: data, filename: name, type: type)
            }
        } catch {
            guard items.contains(where: { $0.id == id }) else { return }
            fail(id: id, failure: (error as? AttachmentPreparationFailure) ?? .unreadable)
        }
    }

    func remove(id: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let removed = items.remove(at: index)
        clearRefusal()
        if let outgoing = removed.outgoing { Task { await AttachmentPreparer.shared.remove(outgoing) } }
    }

    /// Refusal when any staged item violates `capability` at send time (both
    /// prepared attachments and in-flight reserves).
    func sendRefusal(for capability: ChatAttachmentCapability) -> MediaAttachmentRefusal? {
        let ready = items.compactMap(\.outgoing)
        if let refusal = capability.sendRefusal(for: ready) { return refusal }
        let violatesPending = items.contains { item in
            switch (capability.scope, item.hint) {
            case (.all, _), (.photosOnly, .photo): false
            default: true
            }
        }
        return violatesPending ? capability.mediaRefusal : nil
    }

    func showSendRefusal(_ value: MediaAttachmentRefusal) { show(value) }

    func takeReadyAttachments() -> [OutgoingChatAttachment]? {
        guard canSend else { return nil }
        let values = items.compactMap(\.outgoing)
        guard values.count == items.count else { return nil }
        items = []
        clearRefusal()
        return values
    }

    func restore(_ values: [OutgoingChatAttachment]) {
        guard !values.isEmpty else { return }
        let existing = Set(items.map(\.id))
        let restored = values.filter { !existing.contains($0.id) }.map { value in
            let hint: StagedChatAttachment.Hint = switch value.kind {
            case .image: .photo
            case .file: .file
            }
            return StagedChatAttachment(id: value.id,
                                        hint: hint,
                                        displayName: value.filename,
                                        state: .ready(value))
        }
        items = Array((restored + items).prefix(MediaAttachmentPolicy.maximumItems))
    }

    func discardAll() {
        let outgoing = items.compactMap(\.outgoing)
        items = []
        clearRefusal()
        for value in outgoing {
            Task { await AttachmentPreparer.shared.remove(value) }
        }
    }

    func showTooMany() { show(.tooMany(limit: MediaAttachmentPolicy.maximumItems)) }

    #if DEBUG
    func showScriptedRefusal(_ value: MediaAttachmentRefusal) { show(value) }
    #endif

    func draftDidChange() { clearRefusal() }

    private func complete(id: String, outgoing: OutgoingChatAttachment) {
        guard let index = items.firstIndex(where: { $0.id == id }) else {
            Task { await AttachmentPreparer.shared.remove(outgoing) }
            return
        }
        items[index].displayName = outgoing.filename
        items[index].state = .ready(outgoing)
    }

    private func fail(id: String, failure: AttachmentPreparationFailure) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items.remove(at: index)
        let next: MediaAttachmentRefusal = switch failure {
        case .tooLargePhoto: .tooLargePhoto
        case .tooLargeFile: .tooLargeFile
        case .unreadable: .unreadable
        case .notAPhoto: .photosOnly
        }
        if case .tooLargePhoto = next, let current = refusal, current.isTooLarge {
            show(.tooLargeSome(count: current.tooLargeCount + 1))
        } else if case .tooLargeFile = next, let current = refusal, current.isTooLarge {
            show(.tooLargeSome(count: current.tooLargeCount + 1))
        } else {
            show(next)
        }
    }

    private func show(_ value: MediaAttachmentRefusal) {
        if let refusal, refusal.priority > value.priority { return }
        refusal = value
        refusalGeneration &+= 1
        let generation = refusalGeneration
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard let self, generation == self.refusalGeneration else { return }
            self.refusal = nil
        }
    }

    private func clearRefusal() {
        guard refusal != nil else { return }
        refusalGeneration &+= 1
        refusal = nil
    }
}

private final class InitialItemProviderLoad: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<ItemProviderAttachment?, any Error>?
    private var continuation: CheckedContinuation<ItemProviderAttachment?, any Error>?

    init(start: (@escaping @Sendable (Result<ItemProviderAttachment?, any Error>) -> Void) -> Void) {
        start { [weak self] outcome in
            self?.complete(with: outcome)
        }
    }

    private func complete(with outcome: Result<ItemProviderAttachment?, any Error>) {
        let (waiter, isDuplicate): (CheckedContinuation<ItemProviderAttachment?, any Error>?, Bool) = lock.withLock {
            guard result == nil else { return (nil, true) }
            result = outcome
            let pending = continuation
            continuation = nil
            return (pending, false)
        }
        if isDuplicate {
            if case let .success(attachment?) = outcome { attachment.removeTemporaryFile() }
            return
        }
        waiter?.resume(with: outcome)
    }

    func value() async throws -> ItemProviderAttachment? {
        try await withCheckedThrowingContinuation { continuation in
            let existing: Result<ItemProviderAttachment?, any Error>? = lock.withLock {
                if let result { return result }
                self.continuation = continuation
                return nil
            }
            if let existing {
                continuation.resume(with: existing)
            }
        }
    }
}

private enum ItemProviderAttachment: Sendable {
    case photo(Data, String?, UTType?)
    case file(URL, String, UTType?)
    case fileData(Data, String?, UTType?)

    var isPhoto: Bool {
        if case .photo = self { return true }
        return false
    }

    /// Starts the provider's primary load synchronously on the caller's turn so
    /// cross-app `DropDelegate.performDrop(info:)` grants stay live.
    @MainActor
    static func startInitialLoad(_ provider: NSItemProvider, identifier: String,
                                 uploadLimit: UInt64, admitsFiles: Bool = true) -> InitialItemProviderLoad {
        let name = provider.suggestedName
        let type = UTType(identifier)
        if type?.conforms(to: .fileURL) == true {
            return InitialItemProviderLoad { finish in
                provider.loadItem(forTypeIdentifier: identifier, options: nil) { @Sendable item, error in
                    finish(Result {
                        let url = item as? URL ?? (item as? Data).flatMap {
                            try? NSURL.object(withItemProviderData: $0, typeIdentifier: identifier) as URL
                        }
                        guard error == nil, let url else { return nil }
                        return try copyReadableContents(of: url, name: name, declaredType: nil,
                                                        uploadLimit: uploadLimit, admitsFiles: admitsFiles)
                    })
                }
            }
        }

        // A concrete representation lets FileProvider materialize a local copy.
        return InitialItemProviderLoad { finish in
            _ = provider.loadFileRepresentation(forTypeIdentifier: identifier) { url, error in
                finish(Result {
                    guard error == nil, let url else { return nil }
                    return try copyReadableContents(of: url, name: name, declaredType: type,
                                                    uploadLimit: uploadLimit, admitsFiles: admitsFiles)
                })
            }
        }
    }

    @MainActor
    static func finishFallbackLoad(_ provider: NSItemProvider, identifier: String,
                                   hint: StagedChatAttachment.Hint,
                                   uploadLimit: UInt64) async throws -> Self {
        let name = provider.suggestedName
        let type = UTType(identifier)
        if type?.conforms(to: .fileURL) == true {
            throw AttachmentPreparationFailure.unreadable
        }

        if let urlIdentifier = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .fileURL) == true }),
           let file = try await loadFileURL(provider, identifier: urlIdentifier, name: name,
                                            declaredType: type, uploadLimit: uploadLimit) {
            return file
        }

        let data: Data? = await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: identifier) { data, error in
                continuation.resume(returning: error == nil ? data : nil)
            }
        }
        if let data, !data.isEmpty {
            if hint == .photo {
                try AttachmentPreparer.checkSize(data.count, uploadLimit: uploadLimit, tooLarge: .tooLargePhoto)
                return .photo(data, name, type)
            }
            return .fileData(data, name, type)
        }

        if hint == .photo, provider.canLoadObject(ofClass: UIImage.self) {
            let png: Data? = try await withCheckedThrowingContinuation { continuation in
                let loaded: @Sendable ((any NSItemProviderReading)?, (any Error)?) -> Void = { object, error in
                    continuation.resume(with: Result {
                        guard error == nil, let image = object as? UIImage else { return nil }
                        let width = image.size.width * image.scale
                        let height = image.size.height * image.scale
                        // A degenerate image has nothing to attach; only a real
                        // oversized one is "too large".
                        guard width > 0, height > 0 else { throw AttachmentPreparationFailure.unreadable }
                        guard max(width, height) <= 16_384, width * height <= 64_000_000 else {
                            throw AttachmentPreparationFailure.tooLargePhoto
                        }
                        // The PNG is an intermediate. preparePhoto checks the
                        // upload size after scaling and choosing the output codec.
                        return image.pngData()
                    })
                }
                _ = provider.loadObject(ofClass: UIImage.self, completionHandler: loaded)
            }
            if let png { return .photo(png, name, .png) }
        }
        throw AttachmentPreparationFailure.unreadable
    }

    @MainActor
    private static func loadFileURL(_ provider: NSItemProvider, identifier: String, name: String?,
                                    declaredType: UTType?, uploadLimit: UInt64) async throws -> Self? {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier: identifier, options: nil) { @Sendable item, error in
                continuation.resume(with: Result {
                    // Like ShareItemLoader, accept both NSURL and its provider data.
                    let url = item as? URL ?? (item as? Data).flatMap {
                        try? NSURL.object(withItemProviderData: $0, typeIdentifier: identifier) as URL
                    }
                    guard error == nil, let url else { return nil }
                    return try copyReadableContents(of: url, name: name, declaredType: declaredType,
                                                    uploadLimit: uploadLimit)
                })
            }
        }
    }

    private static func copyReadableContents(of url: URL, name: String?, declaredType: UTType?,
                                             uploadLimit: UInt64, admitsFiles: Bool = true) throws -> Self? {
        do {
            return try copyContents(of: url, name: name, declaredType: declaredType, uploadLimit: uploadLimit,
                                    admitsFiles: admitsFiles)
        } catch let failure as AttachmentPreparationFailure where failure != .unreadable {
            throw failure
        } catch {
            return nil
        }
    }

    // The provider owns the URL only until its callback returns. Copy bounded
    // photo bytes or take a private disk copy of a regular file during that callback.
    private static func copyContents(of url: URL, name: String?, declaredType: UTType?,
                                     uploadLimit: UInt64, admitsFiles: Bool) throws -> Self {
        let secured = url.startAccessingSecurityScopedResource()
        defer { if secured { url.stopAccessingSecurityScopedResource() } }
        let info = try AttachmentPreparer.inspectFile(url)
        let type: UTType?
        switch declaredType {
        case nil, .item?, .content?, .data?: type = info.type ?? declaredType
        case let declared? where declared.conforms(to: .svg): type = declared
        default: type = info.type?.conforms(to: .image) == true ? info.type : declaredType
        }
        let filename = name ?? info.name
        if case .photo = MediaAttachmentIntakePolicy.classifyFileURL(contentType: type, isRegularFile: true) {
            try AttachmentPreparer.checkSize(info.size, uploadLimit: uploadLimit, tooLarge: .tooLargePhoto)
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: min(info.size, Int.max - 1) + 1) ?? Data()
            try AttachmentPreparer.checkSize(data.count, uploadLimit: uploadLimit, tooLarge: .tooLargePhoto)
            guard data.count == info.size else { throw AttachmentPreparationFailure.unreadable }
            return .photo(data, filename, type)
        }
        // REQ-BOT-API-PHOTOS-ONLY-01: refuse before the size check or a copy.
        guard admitsFiles else { throw AttachmentPreparationFailure.notAPhoto }

        try AttachmentPreparer.checkSize(info.size, uploadLimit: uploadLimit, tooLarge: .tooLargeFile)
        let manager = FileManager.default
        let copy = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try manager.copyItem(at: url, to: copy)
            return .file(copy, filename, type)
        } catch {
            try? manager.removeItem(at: copy)
            throw error
        }
    }

    func removeTemporaryFile() {
        if case let .file(url, _, _) = self { try? FileManager.default.removeItem(at: url) }
    }
}

private extension MediaAttachmentRefusal {
    var priority: Int {
        switch self {
        case .tooMany: 3
        case .tooLargePhoto, .tooLargeFile, .tooLargeSome: 2
        case .unreadable, .photosOnly, .textOnly, .conversationClosed: 1
        }
    }
    var isTooLarge: Bool {
        switch self {
        case .tooLargePhoto, .tooLargeFile, .tooLargeSome: true
        default: false
        }
    }
    var tooLargeCount: Int {
        switch self {
        case let .tooLargeSome(count): count
        case .tooLargePhoto, .tooLargeFile: 1
        default: 0
        }
    }
}
