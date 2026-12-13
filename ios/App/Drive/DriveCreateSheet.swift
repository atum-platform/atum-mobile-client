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
/// that returns later still lands in the folder the person was looking at,
/// and only for the account session it was opened in (`session`).
struct DriveCreateDestination: Equatable {
    let session: DriveWriteSession
    let parentPath: [String]
    let driveID: String?
    /// The open folder's name, or nil at the Drive's root.
    let folderName: String?

    var parentID: String { session.parentID }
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

    /// The server grant this kind needs (`atum.drive-write/1`).
    var grant: DriveWriteGrant {
        switch self {
        case .folder: .folder
        case .file(.document): .document
        case .file(.spreadsheet): .spreadsheet
        }
    }
}

/// Curated Phosphor glyphs on disk (`Assets.xcassets/Phosphor`) the design
/// bundle has no alias for yet (as `DriveAsset` in `DriveScreen`).
enum DriveCreateAsset {
    static let newFolder = "ph.folder-simple-plus"
    static let upload = "ph.upload-simple"
    static let scan = "ph.scan"
}

/// Immutable presentation tokens for `.fileImporter` and `.photosPicker`
/// (Sol R3 P1 #1): each presentation owns its own UUID and captured
/// `DriveCreateDestination` inside an `.id(presentation.id)` host, so a late
/// callback from picker A can never read picker B's state or adopt picker B's
/// folder/session.
struct DriveFileImporterPresentation: Identifiable {
    let id = UUID()
    let destination: DriveCreateDestination
}

struct DrivePhotoPickerPresentation: Identifiable {
    let id = UUID()
    let destination: DriveCreateDestination
}

/// Structured background work carried by `DriveCreateFlow` and executed by
/// SwiftUI `.task(id:)` on `DriveCreatePresentations`, so tearing down Drive
/// or clearing the request cancels the work cleanly (Sol R2 P1 #1 & #5).
struct DrivePendingCameraCheck: Identifiable {
    let id = UUID()
    let destination: DriveCreateDestination
}

struct DrivePendingPhotoImport: Identifiable {
    let id = UUID()
    let items: [PhotosPickerItem]
    let destination: DriveCreateDestination
}

struct DrivePendingScan: Identifiable {
    let id = UUID()
    let pages: DriveScannedPages
    let destination: DriveCreateDestination
}

/// The `+` flow's presentation state, owned once by `DriveScreen` and shared
/// by the root and every pushed folder.
///
/// Fenced to one immutable account session per presentation: each sheet,
/// picker, scanner and background job holds its own `DriveCreateDestination`
/// captured when that flow began, so a late callback after a newer flow opens
/// can never adopt the newer folder or session (Sol R2 P1 #1). Background scan
/// and photo work runs in SwiftUI `.task(id:)` so removing Drive cancels it
/// before the next page and cleans up scratch files (Sol R2 P1 #5).
@MainActor
@Observable
final class DriveCreateFlow {
    /// Immutable destination bound to the currently presented New sheet.
    var newSheetDestination: DriveCreateDestination?
    /// Immutable presentation token for the active file importer (Sol R3 P1 #1).
    var fileImporterPresentation: DriveFileImporterPresentation?
    /// Immutable presentation token for the active photo picker (Sol R3 P1 #1).
    var photoPickerPresentation: DrivePhotoPickerPresentation?
    /// Immutable destination bound to the currently presented document scanner.
    var scannerDestination: DriveCreateDestination?
    var showsNewSheet = false
    var showsScanner = false
    var showsCameraDenied = false
    var showsUploads = false
    /// The account generation the Uploads sheet was opened in; every queue
    /// control on it passes this back, so a stale sheet changes nothing.
    var uploadsGeneration: UInt64?
    /// A picker or scan that could not be queued, in plain words.
    var failureMessage: String?
    /// Structured `.task(id:)` work cancelled automatically on teardown or invalidation.
    var pendingCameraCheck: DrivePendingCameraCheck?
    var pendingPhotoImport: DrivePendingPhotoImport?
    var pendingScan: DrivePendingScan?
    @ObservationIgnored var handoff: DriveCreateHandoff?

    /// `+`: aims the model at the open folder, captures this account
    /// session for the New sheet, and shows it.
    func begin(parentID: String, parentPath: [String], driveID: String?, folderName: String?,
               model: DriveFeatureModel) {
        guard model.canWrite else { return }
        newSheetDestination = DriveCreateDestination(session: model.writeSession(parentID: parentID),
                                                     parentPath: parentPath, driveID: driveID,
                                                     folderName: folderName)
        model.setCurrentFolder(parentID: parentID, parentPath: parentPath, driveID: driveID)
        handoff = nil
        showsNewSheet = true
    }

    /// The banner's tap: the Uploads sheet, fenced to this account.
    func openUploads(model: DriveFeatureModel) {
        uploadsGeneration = model.writeSessionGeneration
        showsUploads = true
    }

    /// The account changed (or was withdrawn): stop every import and scan,
    /// close every `+` presentation and the Uploads sheet, forget every
    /// captured destination and stale alert.
    func invalidate() {
        withdrawWrites()
        showsUploads = false
        uploadsGeneration = nil
        failureMessage = nil
    }

    /// Writing is off (grants withdrawn, or the Drive is not ready): stop
    /// imports and scans and close the New sheet, the pickers and the
    /// scanner. The Uploads sheet stays, so paused rows remain visible.
    func withdrawWrites() {
        pendingCameraCheck = nil
        pendingPhotoImport = nil
        pendingScan = nil
        handoff = nil
        newSheetDestination = nil
        fileImporterPresentation = nil
        photoPickerPresentation = nil
        scannerDestination = nil
        showsNewSheet = false
        showsScanner = false
        showsCameraDenied = false
    }

    /// Uploads alone were withdrawn: stop imports and scans in flight.
    func withdrawUploads() {
        pendingCameraCheck = nil
        pendingPhotoImport = nil
        pendingScan = nil
        fileImporterPresentation = nil
        photoPickerPresentation = nil
        scannerDestination = nil
        showsScanner = false
    }

    /// A row that opens a system picker or the scanner closes the New sheet
    /// first; `newSheetDismissed` opens it once the sheet is gone.
    func handOff(_ next: DriveCreateHandoff) {
        handoff = next
        showsNewSheet = false
    }

    func newSheetDismissed(model: DriveFeatureModel) {
        let captured = newSheetDestination
        newSheetDestination = nil
        guard let next = handoff else { return }
        handoff = nil
        // The account or the grant may have gone while the sheet closed.
        guard let destination = captured, model.isCurrent(destination.session),
              model.canPerform(.upload) else { return }
        switch next {
        case .uploadFiles:
            fileImporterPresentation = DriveFileImporterPresentation(destination: destination)
        case .photos:
            photoPickerPresentation = DrivePhotoPickerPresentation(destination: destination)
        case .scan:
            pendingCameraCheck = DrivePendingCameraCheck(destination: destination)
        }
    }

    /// The scanner only after camera access: asked once, and if it is off the
    /// calm camera-off alert with Open Settings, never a dead camera.
    func runCameraCheck(_ check: DrivePendingCameraCheck, model: DriveFeatureModel) async {
        defer {
            if pendingCameraCheck?.id == check.id { pendingCameraCheck = nil }
        }
        guard DriveDocumentScanner.isSupported else { return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                if !Task.isCancelled, model.isCurrent(check.destination.session) { showsCameraDenied = true }
                return
            }
        default:
            if model.isCurrent(check.destination.session) { showsCameraDenied = true }
            return
        }
        guard !Task.isCancelled, model.isCurrent(check.destination.session),
              model.canPerform(.upload) else { return }
        scannerDestination = check.destination
        showsScanner = true
    }

    // MARK: Queueing picked files

    /// Upload files: each chosen file is read under its security scope and
    /// staged by the model before the scope closes, strictly into the
    /// immutable `presentation` token bound when this importer opened
    /// (Sol R3 P1 #1). A late callback from a superseded presentation is dropped.
    func importFiles(_ result: Result<[URL], any Error>,
                     for presentation: DriveFileImporterPresentation,
                     model: DriveFeatureModel,
                     copy: DriveCopy) {
        guard fileImporterPresentation?.id == presentation.id else { return }
        fileImporterPresentation = nil
        let destination = presentation.destination
        let urls: [URL]
        switch result {
        case let .success(picked):
            urls = picked
        case let .failure(error):
            if (error as? CocoaError)?.code == .userCancelled { return }
            if model.isCurrent(destination.session) {
                failureMessage = copy.writeFailure(.fileUnreadable, isUpload: true)
            }
            return
        }
        var firstFailure: DriveWriteFailure?
        for url in urls {
            // Checked before every file: a switch mid-batch stages nothing more.
            guard canQueue(into: destination, model: model) else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                try enqueue(fileURL: url, fileName: url.lastPathComponent,
                            contentType: DriveUploadContentType.of(url), into: destination, model: model)
            } catch {
                firstFailure = firstFailure ?? Self.writeFailure(error)
            }
        }
        report(firstFailure, copy: copy)
    }

    /// Captures the photo picker's immutable `presentation` token and selected
    /// items into a structured `.task(id:)` request (Sol R3 P1 #1). A late
    /// selection from a superseded picker is ignored.
    func startPhotoImport(items: [PhotosPickerItem],
                          for presentation: DrivePhotoPickerPresentation,
                          model: DriveFeatureModel) {
        guard !items.isEmpty, photoPickerPresentation?.id == presentation.id else { return }
        photoPickerPresentation = nil
        let destination = presentation.destination
        guard canQueue(into: destination, model: model) else { return }
        pendingPhotoImport = DrivePendingPhotoImport(items: items, destination: destination)
    }

    /// Photos and videos: each item arrives as a file (never all in memory),
    /// keeps its own name and type, and is staged by the model. Executed inside
    /// SwiftUI `.task(id:)` so teardown or invalidation cancels cleanly.
    func runPhotoImport(_ request: DrivePendingPhotoImport, model: DriveFeatureModel, copy: DriveCopy) async {
        defer {
            if pendingPhotoImport?.id == request.id { pendingPhotoImport = nil }
        }
        var firstFailure: DriveWriteFailure?
        for item in request.items {
            guard !Task.isCancelled, canQueue(into: request.destination, model: model) else { return }
            do {
                guard let picked = try await item.loadTransferable(type: DrivePickedFile.self) else {
                    throw DriveWriteFailure.fileUnreadable
                }
                defer { picked.discard() }
                // The load may have outlived the account or the grant.
                guard !Task.isCancelled, canQueue(into: request.destination, model: model) else { return }
                let type = DriveUploadContentType.photoType(of: picked.url,
                                                            supported: item.supportedContentTypes)
                let name = DriveUploadNaming.photoFileName(picked.url.lastPathComponent,
                                                           fileExtension: type?.preferredFilenameExtension,
                                                           date: Date())
                try enqueue(fileURL: picked.url, fileName: name,
                            contentType: type?.preferredMIMEType ?? DriveUploadContentType.fallbackMIME,
                            into: request.destination, model: model)
            } catch {
                if Task.isCancelled { return }
                firstFailure = firstFailure ?? Self.writeFailure(error)
            }
        }
        guard !Task.isCancelled, model.isCurrent(request.destination.session) else { return }
        report(firstFailure, copy: copy)
    }

    /// Captures the scanner's immutable destination and scanned pages into a
    /// structured `.task(id:)` request so leaving Drive cancels rendering
    /// before the next page and cleans up the partial PDF (Sol R2 P1 #5).
    func queueScan(_ pages: DriveScannedPages, into destination: DriveCreateDestination?,
                   model: DriveFeatureModel) {
        guard let destination, canQueue(into: destination, model: model) else { return }
        pendingScan = DrivePendingScan(pages: pages, destination: destination)
    }

    func runScan(_ request: DrivePendingScan, model: DriveFeatureModel, copy: DriveCopy) async {
        defer {
            if pendingScan?.id == request.id { pendingScan = nil }
        }
        let name = DriveUploadNaming.scanFileName(base: copy.create(.scannedDocument), date: Date())
        let pdf: URL
        do {
            pdf = try await DriveScanPDF.write(request.pages)
        } catch {
            guard !Task.isCancelled, !(error is CancellationError),
                  model.isCurrent(request.destination.session) else { return }
            failureMessage = copy.create(.scanFailed)
            return
        }
        defer { DriveScanPDF.discard(pdf) }
        guard !Task.isCancelled, canQueue(into: request.destination, model: model) else { return }
        do {
            try enqueue(fileURL: pdf, fileName: name, contentType: "application/pdf",
                        into: request.destination, model: model)
        } catch {
            report(Self.writeFailure(error), copy: copy)
        }
    }

    /// Whether `destination` may still receive an upload: same model, same
    /// account session, and the server still grants uploads.
    private func canQueue(into destination: DriveCreateDestination, model: DriveFeatureModel) -> Bool {
        model.isCurrent(destination.session) && model.canPerform(.upload)
    }

    private func enqueue(fileURL: URL, fileName: String, contentType: String,
                         into destination: DriveCreateDestination, model: DriveFeatureModel) throws {
        try model.enqueueUpload(fileURL: fileURL, fileName: fileName, contentType: contentType,
                                parentID: destination.parentID, parentPath: destination.parentPath,
                                driveID: destination.driveID, deduplicateOnCollision: true,
                                expectedGeneration: destination.session.generation)
    }

    private func report(_ failure: DriveWriteFailure?, copy: DriveCopy) {
        guard let failure, failure != .cancelled else { return }
        failureMessage = copy.writeFailure(failure, isUpload: true)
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
    /// "Sign in again" on an upload row: the app's account re-authentication.
    let reauthenticate: (@MainActor () async -> Bool)?

    private var copy: DriveCopy { DriveCopy(design: design) }

    func body(content: Content) -> some View {
        content
            // The account fence: another account (or none) closes and
            // cancels everything `+` or Uploads opened for the old one; a
            // withdrawn grant closes the New sheet, pickers and scanner.
            .onChange(of: model.writeSessionGeneration) { _, _ in flow.invalidate() }
            .onChange(of: model.canWrite) { _, writable in
                if !writable { flow.withdrawWrites() }
            }
            .onChange(of: model.canPerform(.upload)) { _, allowed in
                if !allowed { flow.withdrawUploads() }
            }
            // Structured `.task(id:)` lifecycle: leaving Drive or clearing the
            // request cancels camera permission, photo import, or PDF rendering
            // immediately and removes any partial PDF (Sol R2 P1 #5).
            .task(id: flow.pendingCameraCheck?.id) {
                guard let check = flow.pendingCameraCheck else { return }
                await flow.runCameraCheck(check, model: model)
            }
            .task(id: flow.pendingPhotoImport?.id) {
                guard let request = flow.pendingPhotoImport else { return }
                await flow.runPhotoImport(request, model: model, copy: copy)
            }
            .task(id: flow.pendingScan?.id) {
                guard let request = flow.pendingScan else { return }
                await flow.runScan(request, model: model, copy: copy)
            }
            .atumSheet(isPresented: $flow.showsNewSheet, onDismiss: { flow.newSheetDismissed(model: model) }) {
                if let destination = flow.newSheetDestination {
                    DriveNewSheet(design: design, model: model, flow: flow, destination: destination)
                        .atumDesign(design)
                }
            }
            .background {
                if let presentation = flow.fileImporterPresentation {
                    DriveFileImporterHost(presentation: presentation, flow: flow, model: model, copy: copy)
                        .id(presentation.id)
                }
                if let presentation = flow.photoPickerPresentation {
                    DrivePhotoPickerHost(presentation: presentation, flow: flow, model: model)
                        .id(presentation.id)
                }
            }
            .atumFullScreenCover(isPresented: $flow.showsScanner, onDismiss: { flow.scannerDestination = nil }) {
                let capturedDestination = flow.scannerDestination
                DriveDocumentScanner { outcome in
                    flow.showsScanner = false
                    flow.scannerDestination = nil
                    switch outcome {
                    case let .scanned(pages):
                        flow.queueScan(pages, into: capturedDestination, model: model)
                    case .failed:
                        if let capturedDestination, model.isCurrent(capturedDestination.session) {
                            flow.failureMessage = copy.create(.scanFailed)
                        }
                    case .cancelled:
                        break
                    }
                }
                .ignoresSafeArea()
            }
            .atumSheet(isPresented: $flow.showsUploads, onDismiss: { flow.uploadsGeneration = nil }) {
                if let generation = flow.uploadsGeneration {
                    DriveUploadQueueSheet(design: design, model: model,
                                          generation: generation,
                                          reauthenticate: reauthenticate)
                        .atumDesign(design)
                }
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

// MARK: - Isolated picker hosts (Sol R3 P1 #1)

/// Owns one `.fileImporter` presentation keyed by `presentation.id`, binding
/// its completion closure immutably to `presentation` so a late callback from
/// an earlier picker can never adopt a newer picker's destination or session.
private struct DriveFileImporterHost: View {
    let presentation: DriveFileImporterPresentation
    @Bindable var flow: DriveCreateFlow
    @Bindable var model: DriveFeatureModel
    let copy: DriveCopy

    @State private var presented = false
    @State private var didDeliver = false

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear { presented = true }
            .fileImporter(isPresented: $presented, allowedContentTypes: [.item],
                          allowsMultipleSelection: true) { result in
                guard !didDeliver else { return }
                didDeliver = true
                flow.importFiles(result, for: presentation, model: model, copy: copy)
            }
    }
}

/// Owns one `.photosPicker` presentation keyed by `presentation.id`, keeping
/// both the picker selection and the captured `presentation` token private to
/// this presentation instance.
private struct DrivePhotoPickerHost: View {
    let presentation: DrivePhotoPickerPresentation
    @Bindable var flow: DriveCreateFlow
    @Bindable var model: DriveFeatureModel

    @State private var presented = false
    @State private var selection = [PhotosPickerItem]()
    @State private var didDeliver = false

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear { presented = true }
            .photosPicker(isPresented: $presented, selection: $selection,
                          maxSelectionCount: nil, selectionBehavior: .ordered,
                          matching: .any(of: [.images, .videos]), preferredItemEncoding: .current)
            .onChange(of: selection) { _, items in
                guard !items.isEmpty, !didDeliver else { return }
                didDeliver = true
                selection = []
                flow.startPhotoImport(items: items, for: presentation, model: model)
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
    let destination: DriveCreateDestination

    @Environment(\.colorScheme) private var scheme
    @State private var path = [DriveNewItemKind]()
    private var copy: DriveCopy { DriveCopy(design: design) }
    private var kit: AtumKit { design.kit }
    private var visual: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                // Each row only for a kind the server grants (`atum.drive-write/1`).
                let creates = model.canPerform(.folder) || model.canPerform(.document)
                    || model.canPerform(.spreadsheet)
                if creates {
                    Section {
                        if model.canPerform(.folder) {
                            row(copy.newFolder, image: DriveCreateAsset.newFolder, id: "folder") {
                                path.append(.folder)
                            }
                        }
                        if model.canPerform(.document) {
                            row(copy.create(.newDocument), image: DriveKindFamily.document.glyph(design),
                                id: "document") {
                                path.append(.file(.document))
                            }
                        }
                        if model.canPerform(.spreadsheet) {
                            row(copy.create(.newSpreadsheet), image: DriveKindFamily.spreadsheet.glyph(design),
                                id: "spreadsheet") {
                                path.append(.file(.spreadsheet))
                            }
                        }
                    } header: {
                        destinationHeader
                    }
                }
                if model.canPerform(.upload) {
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
                    } header: {
                        if !creates { destinationHeader }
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
                DriveNamePrompt(design: design, model: model, flow: flow, destination: destination, kind: kind)
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("drive.new")
        // The grants are re-read each time the sheet opens; a withdrawn
        // kind's row disappears, and no grant at all closes the sheet.
        .task { await model.refreshWriteCapability() }
    }

    /// "In Reports" in a folder; nothing at the root (the sheet's title
    /// already says Drive).
    @ViewBuilder private var destinationHeader: some View {
        if let folder = destination.folderName {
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
    let destination: DriveCreateDestination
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
        let parentID = destination.parentID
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
        guard !creating else { return }
        // Same account session and the kind still granted, checked again here.
        guard model.isCurrent(destination.session), model.canPerform(kind.grant) else {
            flow.showsNewSheet = false
            return
        }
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
                                                 parentPath: destination.parentPath, driveID: destination.driveID,
                                                 expectedGeneration: destination.session.generation)
                case let .file(fileKind):
                    try await model.createDocument(named: requested, kind: fileKind, in: destination.parentID,
                                                   parentPath: destination.parentPath, driveID: destination.driveID,
                                                   expectedGeneration: destination.session.generation)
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
