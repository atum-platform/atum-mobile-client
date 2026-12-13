import AVFoundation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import AtumNativeAPI
import AtumDrive

// RD-9 · Drive creation (+). The New sheet, its name prompt, the pickers and
// the scanner's permission path. Every action drives the real
// `DriveFeatureModel` write and upload API against the folder that was open
// when + was tapped; the model refreshes that folder after a create, and the
// upload queue (`DriveUploadQueueViews.swift`) shows each upload's progress.

/// The folder a `+` action writes into, fixed when `+` is tapped so a picker
/// that returns later still lands in the folder the person was looking at.
struct DriveCreateDestination: Equatable {
    let parentID: String
    let parentPath: [String]
    let driveID: String?
    /// The open folder's name, or nil at the Drive's root.
    let folderName: String?
}

/// What the New sheet hands on once it has closed (a picker or the scanner
/// cannot open over a sheet that is still on screen).
enum DriveCreateHandoff {
    case uploadFiles
    case photos
    case scan
}

/// One kind of item the name prompt creates.
enum DriveNewItemKind: Hashable {
    case folder
    case file(DriveNewFileKind)
}

/// Curated Phosphor glyphs on disk (`Assets.xcassets/Phosphor`) the design
/// bundle has no alias for yet (as `DriveAsset` in `DriveScreen`).
enum DriveCreateAsset {
    static let newFolder = "ph.folder-simple-plus"
    static let upload = "ph.upload-simple"
    static let scan = "ph.scan"
}

/// The `+` flow's presentation state, owned once by `DriveScreen` and shared
/// by the root and every pushed folder.
@MainActor
@Observable
final class DriveCreateFlow {
    var destination: DriveCreateDestination?
    var showsNewSheet = false
    var showsFileImporter = false
    var showsPhotoPicker = false
    var photoSelection = [PhotosPickerItem]()
    var showsScanner = false
    var showsCameraDenied = false
    var showsUploads = false
    /// A picker or scan that could not be queued, in plain words.
    var failureMessage: String?
    @ObservationIgnored var handoff: DriveCreateHandoff?

    /// `+`: aims the model at the open folder and shows the New sheet.
    func begin(_ destination: DriveCreateDestination, model: DriveFeatureModel) {
        self.destination = destination
        model.setCurrentFolder(parentID: destination.parentID, parentPath: destination.parentPath,
                               driveID: destination.driveID)
        handoff = nil
        showsNewSheet = true
    }

    /// A row that opens a system picker or the scanner closes the New sheet
    /// first; `newSheetDismissed` opens it once the sheet is gone.
    func handOff(_ next: DriveCreateHandoff) {
        handoff = next
        showsNewSheet = false
    }

    func newSheetDismissed() {
        guard let next = handoff else { return }
        handoff = nil
        switch next {
        case .uploadFiles: showsFileImporter = true
        case .photos: showsPhotoPicker = true
        case .scan: Task { await beginScan() }
        }
    }

    /// The scanner only after camera access: asked once, and if it is off the
    /// calm camera-off alert with Open Settings, never a dead camera.
    func beginScan() async {
        guard DriveDocumentScanner.isSupported else { return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            showsScanner = true
        case .notDetermined:
            if await AVCaptureDevice.requestAccess(for: .video) {
                showsScanner = true
            } else {
                showsCameraDenied = true
            }
        default:
            showsCameraDenied = true
        }
    }

    // MARK: Queueing picked files

    /// Upload files: each chosen file is read under its security scope and
    /// staged by the model before the scope closes.
    func importFiles(_ result: Result<[URL], any Error>, model: DriveFeatureModel, copy: DriveCopy) {
        let urls: [URL]
        switch result {
        case let .success(picked):
            urls = picked
        case let .failure(error):
            if (error as? CocoaError)?.code == .userCancelled { return }
            failureMessage = copy.writeFailure(.fileUnreadable, isUpload: true)
            return
        }
        guard let destination else { return }
        var firstFailure: DriveWriteFailure?
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                try enqueue(fileURL: url, fileName: url.lastPathComponent,
                            contentType: DriveUploadContentType.of(url), into: destination, model: model)
            } catch {
                firstFailure = firstFailure ?? Self.writeFailure(error)
            }
        }
        if let firstFailure { failureMessage = copy.writeFailure(firstFailure, isUpload: true) }
    }

    /// Photos and videos: each item arrives as a file (never all in memory),
    /// keeps its own name and type, and is staged by the model.
    func importPhotos(model: DriveFeatureModel, copy: DriveCopy) async {
        let items = photoSelection
        guard !items.isEmpty else { return }
        photoSelection = []
        guard let destination else { return }
        var firstFailure: DriveWriteFailure?
        for item in items {
            do {
                guard let picked = try await item.loadTransferable(type: DrivePickedFile.self) else {
                    throw DriveWriteFailure.fileUnreadable
                }
                defer { picked.discard() }
                let type = DriveUploadContentType.photoType(of: picked.url, supported: item.supportedContentTypes)
                let name = DriveUploadNaming.photoFileName(picked.url.lastPathComponent,
                                                           fileExtension: type?.preferredFilenameExtension, date: Date())
                try enqueue(fileURL: picked.url, fileName: name,
                            contentType: type?.preferredMIMEType ?? DriveUploadContentType.fallbackMIME,
                            into: destination, model: model)
            } catch {
                firstFailure = firstFailure ?? Self.writeFailure(error)
            }
        }
        if let firstFailure { failureMessage = copy.writeFailure(firstFailure, isUpload: true) }
    }

    /// Scan document: the rendered PDF, named "Scanned document 2026-12-13.pdf"
    /// (the model numbers it if that name is taken).
    func queueScan(_ pdf: Data, model: DriveFeatureModel, copy: DriveCopy) {
        guard let destination else { return }
        let name = DriveUploadNaming.scanFileName(base: copy.create(.scannedDocument), date: Date())
        do {
            try model.enqueueUpload(data: pdf, fileName: name, contentType: "application/pdf",
                                    parentID: destination.parentID, parentPath: destination.parentPath,
                                    driveID: destination.driveID, deduplicateOnCollision: true)
        } catch {
            failureMessage = copy.writeFailure(Self.writeFailure(error), isUpload: true)
        }
    }

    private func enqueue(fileURL: URL, fileName: String, contentType: String,
                         into destination: DriveCreateDestination, model: DriveFeatureModel) throws {
        try model.enqueueUpload(fileURL: fileURL, fileName: fileName, contentType: contentType,
                                parentID: destination.parentID, parentPath: destination.parentPath,
                                driveID: destination.driveID, deduplicateOnCollision: true)
    }

    static func writeFailure(_ error: any Error) -> DriveWriteFailure {
        error as? DriveWriteFailure ?? .fileUnreadable
    }
}

// MARK: - The + button

/// Drive's `+` (accessible "New", `drive.newButton`): on Home's 44 pt glass
/// circle in the root header, a plain bar glyph in a folder's bar. Shown only
/// while the Drive is ready and writable (`DriveFeatureModel.canWrite`).
struct DriveNewButton: View {
    let design: LiveDesign
    let inBar: Bool
    let action: () -> Void

    var body: some View {
        let copy = DriveCopy(design: design)
        Button(action: action) {
            if inBar {
                design.barIcon(AtumGlyph.plus.rawValue)
            } else {
                PhoneRootHeaderGlyph(design: design, glyph: .plus)
            }
        }
        .modifier(DriveNewButtonGlass(design: design, enabled: !inBar))
        .accessibilityLabel(copy.create(.newButtonAccessibility))
        .accessibilityIdentifier("drive.newButton")
    }
}

private struct DriveNewButtonGlass: ViewModifier {
    let design: LiveDesign
    let enabled: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if enabled {
            content.modifier(PhoneRootHeaderGlass(design: design))
        } else {
            content
        }
    }
}

// MARK: - Presentations

/// Every `+` presentation, attached once at `DriveScreen`: the New sheet, the
/// file importer, the photo picker, the scanner, the camera-off alert, the
/// Uploads sheet and the could-not-queue alert.
struct DriveCreatePresentations: ViewModifier {
    let design: LiveDesign
    @Bindable var model: DriveFeatureModel
    @Bindable var flow: DriveCreateFlow

    private var copy: DriveCopy { DriveCopy(design: design) }

    func body(content: Content) -> some View {
        content
            .atumSheet(isPresented: $flow.showsNewSheet, onDismiss: { flow.newSheetDismissed() }) {
                DriveNewSheet(design: design, model: model, flow: flow)
                    .atumDesign(design)
            }
            .fileImporter(isPresented: $flow.showsFileImporter, allowedContentTypes: [.item],
                          allowsMultipleSelection: true) { result in
                flow.importFiles(result, model: model, copy: copy)
            }
            .photosPicker(isPresented: $flow.showsPhotoPicker, selection: $flow.photoSelection,
                          maxSelectionCount: nil, selectionBehavior: .ordered,
                          matching: .any(of: [.images, .videos]), preferredItemEncoding: .current)
            .onChange(of: flow.photoSelection) { _, items in
                guard !items.isEmpty else { return }
                Task { await flow.importPhotos(model: model, copy: copy) }
            }
            .atumFullScreenCover(isPresented: $flow.showsScanner) {
                DriveDocumentScanner { outcome in
                    flow.showsScanner = false
                    switch outcome {
                    case let .scanned(pdf): flow.queueScan(pdf, model: model, copy: copy)
                    case .failed: flow.failureMessage = copy.create(.scanFailed)
                    case .cancelled: break
                    }
                }
                .ignoresSafeArea()
            }
            .atumSheet(isPresented: $flow.showsUploads) {
                DriveUploadQueueSheet(design: design, model: model)
                    .atumDesign(design)
            }
            .alert(copy.create(.cameraDeniedTitle), isPresented: $flow.showsCameraDenied) {
                Button(copy.create(.openSettingsAction)) {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .accessibilityIdentifier("drive.camera.openSettings")
                Button(copy.cancel, role: .cancel) {}
            } message: {
                Text(copy.create(.cameraDeniedBody))
            }
            .alert(
                copy.create(.uploadFailed),
                isPresented: Binding(get: { flow.failureMessage != nil },
                                     set: { if !$0 { flow.failureMessage = nil } }),
                presenting: flow.failureMessage
            ) { _ in
                Button(copy.dismiss, role: .cancel) { flow.failureMessage = nil }
            } message: { message in
                Text(message)
            }
    }
}

// MARK: - The New sheet

/// "New in Drive": six rows, each one a real action, in a medium sheet. The
/// three create rows push the name prompt inside the sheet; the three
/// pickers close it and open over Drive.
struct DriveNewSheet: View {
    let design: LiveDesign
    @Bindable var model: DriveFeatureModel
    @Bindable var flow: DriveCreateFlow

    @Environment(\.colorScheme) private var scheme
    @State private var path = [DriveNewItemKind]()
    private var copy: DriveCopy { DriveCopy(design: design) }
    private var kit: AtumKit { design.kit }
    private var visual: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    row(copy.newFolder, image: DriveCreateAsset.newFolder, id: "folder") {
                        path.append(.folder)
                    }
                    row(copy.create(.newDocument), image: DriveKindFamily.document.glyph(design), id: "document") {
                        path.append(.file(.document))
                    }
                    row(copy.create(.newSpreadsheet), image: DriveKindFamily.spreadsheet.glyph(design),
                        id: "spreadsheet") {
                        path.append(.file(.spreadsheet))
                    }
                } header: {
                    destinationHeader
                }
                Section {
                    row(copy.create(.uploadFiles), image: DriveCreateAsset.upload, id: "uploadFiles") {
                        flow.handOff(.uploadFiles)
                    }
                    row(copy.photosAndVideos, image: design.symbol("Photo"), id: "photos") {
                        flow.handOff(.photos)
                    }
                    // Listed only where VisionKit's document camera exists.
                    if DriveDocumentScanner.isSupported {
                        row(copy.create(.scanDocument), image: DriveCreateAsset.scan, id: "scan") {
                            flow.handOff(.scan)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(visual.color(.ground, scheme: scheme).ignoresSafeArea())
            .navigationTitle(copy.create(.sheetTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(copy.cancel) { flow.showsNewSheet = false }
                        .accessibilityIdentifier("drive.new.cancel")
                }
            }
            .navigationDestination(for: DriveNewItemKind.self) { kind in
                DriveNamePrompt(design: design, model: model, flow: flow, kind: kind)
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("drive.new")
    }

    /// "In Reports" in a folder; nothing at the root (the sheet's title
    /// already says Drive).
    @ViewBuilder private var destinationHeader: some View {
        if let folder = flow.destination?.folderName {
            Text(copy.create(.destinationInFolder, ["folder": folder]))
                .font(.footnote)
                .foregroundStyle(visual.color(.soft, scheme: scheme))
                .textCase(nil)
                .lineLimit(1)
                .truncationMode(.middle)
                .accessibilityIdentifier("drive.new.destination")
        }
    }

    private func row(_ title: String, image: String, id: String,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label {
                Text(title)
                    .foregroundStyle(visual.color(.ink, scheme: scheme))
            } icon: {
                Image(image)
                    .foregroundStyle(visual.color(.soft, scheme: scheme))
            }
            .frame(maxWidth: .infinity, minHeight: kit.phoneControlHeight(.regular), alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(visual.color(.cell, scheme: scheme))
        .accessibilityIdentifier("drive.new." + id)
    }
}

// MARK: - The name prompt

/// One field, prefilled with a free name ("Untitled folder 2",
/// "Untitled document.md") with its stem selected, and Create. A refusal
/// stays here in plain words, so the name can be fixed in place.
struct DriveNamePrompt: View {
    let design: LiveDesign
    @Bindable var model: DriveFeatureModel
    @Bindable var flow: DriveCreateFlow
    let kind: DriveNewItemKind

    @Environment(\.colorScheme) private var scheme
    @State private var name = ""
    @State private var selection: TextSelection?
    @State private var error: String?
    @State private var creating = false
    @State private var created = false
    @FocusState private var focused: Bool

    private var copy: DriveCopy { DriveCopy(design: design) }
    private var kit: AtumKit { design.kit }
    private var visual: AtumVisualSystem { AtumVisualSystem(design: design) }

    private var title: String {
        switch kind {
        case .folder: copy.newFolder
        case .file(.document): copy.create(.newDocument)
        case .file(.spreadsheet): copy.create(.newSpreadsheet)
        }
    }

    var body: some View {
        List {
            Section {
                TextField(copy.create(.namePlaceholder), text: $name, selection: $selection)
                    .focused($focused)
                    .submitLabel(.done)
                    .textInputAutocapitalization(.sentences)
                    .autocorrectionDisabled()
                    .disabled(creating)
                    .onSubmit { submit() }
                    .onChange(of: name) { _, _ in error = nil }
                    .accessibilityLabel(copy.name)
                    .accessibilityIdentifier("drive.new.name")
                    .listRowBackground(visual.color(.cell, scheme: scheme))
            } header: {
                Text(copy.name)
                    .textCase(nil)
            } footer: {
                if let error {
                    Label {
                        Text(error)
                    } icon: {
                        Image(visual.symbol(.alertCircle))
                    }
                    .font(.footnote)
                    .foregroundStyle(visual.color(.danger, scheme: scheme))
                    .accessibilityIdentifier("drive.new.error")
                } else if creating {
                    HStack(spacing: kit.space(.s2)) {
                        ProgressView().controlSize(.small)
                        Text(copy.creating)
                    }
                    .font(.footnote)
                    .foregroundStyle(visual.color(.soft, scheme: scheme))
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("drive.new.creating")
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(visual.color(.ground, scheme: scheme).ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(creating)
        .interactiveDismissDisabled(creating)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(copy.createAction) { submit() }
                    .disabled(creating)
                    .accessibilityIdentifier("drive.new.create")
            }
        }
        .sensoryFeedback(.success, trigger: created)
        .sensoryFeedback(.error, trigger: error) { _, new in new != nil }
        .onAppear(perform: prefill)
    }

    /// A name the open folder does not already use, with the part before
    /// the extension selected so typing replaces just that.
    private func prefill() {
        guard name.isEmpty else { return }
        let parentID = flow.destination?.parentID
        switch kind {
        case .folder:
            name = model.suggestedUniqueFolderName(base: copy.create(.untitledFolder), parentID: parentID)
        case let .file(fileKind):
            let base = copy.create(fileKind == .document ? .untitledDocument : .untitledSpreadsheet)
            name = model.suggestedUniqueDocumentName(base: base, kind: fileKind, parentID: parentID)
        }
        let stemEnd: String.Index
        if case .file = kind, let dot = name.lastIndex(of: "."), dot > name.startIndex {
            stemEnd = dot
        } else {
            stemEnd = name.endIndex
        }
        selection = TextSelection(range: name.startIndex..<stemEnd)
        focused = true
    }

    private func submit() {
        guard !creating, let destination = flow.destination else { return }
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            error = copy.create(.errorNameEmpty)
            return
        }
        creating = true
        error = nil
        let requested = name
        Task {
            defer { creating = false }
            do {
                switch kind {
                case .folder:
                    try await model.createFolder(named: requested, in: destination.parentID,
                                                 parentPath: destination.parentPath, driveID: destination.driveID)
                case let .file(fileKind):
                    try await model.createDocument(named: requested, kind: fileKind, in: destination.parentID,
                                                   parentPath: destination.parentPath, driveID: destination.driveID)
                }
                created = true
                flow.showsNewSheet = false
            } catch {
                let failure = DriveCreateFlow.writeFailure(error)
                guard failure != .cancelled else { return }
                self.error = copy.writeFailure(failure, isUpload: false)
            }
        }
    }
}

// MARK: - Picked media and content types

/// A photo or video from the picker as a file of its own: copied (cloned on
/// APFS) out of the picker's short-lived file into a private scratch folder
/// the model then stages from. `discard()` removes the scratch copy.
struct DrivePickedFile: Transferable, Sendable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        // Pictures and movies first (the picker's own types), then anything.
        FileRepresentation(importedContentType: .image) { try copy($0) }
        FileRepresentation(importedContentType: .movie) { try copy($0) }
        FileRepresentation(importedContentType: .item) { try copy($0) }
    }

    private static func copy(_ received: ReceivedTransferredFile) throws -> DrivePickedFile {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("DriveImport-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(received.file.lastPathComponent)
        do {
            try FileManager.default.copyItem(at: received.file, to: target)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return DrivePickedFile(url: target)
    }

    func discard() {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}

/// Upload MIME types: the file's own type, never a guess from its bytes.
enum DriveUploadContentType {
    static let fallbackMIME = "application/octet-stream"

    /// A picked file's MIME type: its own resource type, then its extension.
    static func of(_ url: URL) -> String {
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            ?? UTType(filenameExtension: url.pathExtension)
        return type?.preferredMIMEType ?? fallbackMIME
    }

    /// A photo's type: the picker's type that matches the file's extension,
    /// else the extension's own, else the picker's first.
    static func photoType(of url: URL, supported: [UTType]) -> UTType? {
        let byExtension = UTType(filenameExtension: url.pathExtension)
        if let byExtension, let match = supported.first(where: { $0 == byExtension || $0.conforms(to: byExtension) }) {
            return match
        }
        return byExtension ?? supported.first
    }
}
