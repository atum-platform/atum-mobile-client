import AtumNativeAPI
import CoreGraphics
import Foundation
import ImageIO
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// Team Space › Workspace settings (REQ-TEAMSPACE-WORKSPACE-LOGO-POLICY-01): the
// owner/admin company logo and who can create channels (Desktop `0.20.87`
// `company-avatar-settings.tsx` and `policy-control.tsx`). The logo is uploaded
// to this account's Matrix media first; only its `mxc://` URI is sent to
// `POST /set-avatar`. The policy control paints the choice at once and rolls
// back with the reason when the Platform refuses it.

/// Bridge handed from `TeamSpaceTabHost` into the company sheet's Workspace tab.
struct CompanyWorkspaceAdminActions {
    let store: CompanyWorkspaceAdminStore
    let generation: UInt64
    let isActiveAdmin: @MainActor (String) -> Bool
    /// Prepared logo bytes to this account's Matrix media; only an `mxc://` answer, else nil.
    let uploadLogo: @MainActor (_ data: Data, _ mimeType: String) async -> String?
    /// The company's logo as its rooms show it now (before any saved override).
    let roomLogoURI: @MainActor (_ companyID: String) -> String?
    /// A logo was saved: re-read what depends on it (the workspace accent's avatar revision).
    let onLogoUpdated: @MainActor (_ companyID: String, _ avatarURI: String) -> Void

    @MainActor init(store: CompanyWorkspaceAdminStore,
                    isActiveAdmin: @escaping @MainActor (String) -> Bool,
                    uploadLogo: @escaping @MainActor (_ data: Data, _ mimeType: String) async -> String?,
                    roomLogoURI: @escaping @MainActor (_ companyID: String) -> String?,
                    onLogoUpdated: @escaping @MainActor (_ companyID: String, _ avatarURI: String) -> Void) {
        self.store = store
        generation = store.generation
        self.isActiveAdmin = isActiveAdmin
        self.uploadLogo = uploadLogo
        self.roomLogoURI = roomLogoURI
        self.onLogoUpdated = onLogoUpdated
    }

    @MainActor func isCurrent(companyID: String) -> Bool {
        !Task.isCancelled && store.isCurrent(generation: generation) && isActiveAdmin(companyID)
            && store.state(for: companyID)?.role != .member
    }
}

/// A picked photo, cropped to its centre square and bounded to 512×512.
struct CompanyLogoPhoto: Equatable, Sendable {
    let data: Data
    let mimeType: String
    let pixelSide: Int
}

/// Decodes, orients, centre-crops and downsamples off the main actor. Opaque
/// photos become JPEG; anything with transparency stays PNG so a logo's clear
/// background survives.
enum CompanyLogoPhotoPreparer {
    static let maximumSide = 512
    /// Larger pickings are refused before decoding.
    static let maximumInputBytes = 40 * 1_024 * 1_024

    static func prepare(_ data: Data) async -> CompanyLogoPhoto? {
        await Task.detached(priority: .userInitiated) { prepareNow(data) }.value
    }

    nonisolated static func prepareNow(_ data: Data, maximumSide: Int = maximumSide) -> CompanyLogoPhoto? {
        guard !data.isEmpty, data.count <= maximumInputBytes, maximumSide > 0,
              let source = CGImageSourceCreateWithData(data as CFData,
                                                       [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0
        else { return nil }
        // Ask for a thumbnail whose short side still covers the target square.
        let long = max(width, height), short = min(width, height)
        let wantedLong = min(long, max(maximumSide, Int((Double(maximumSide) * Double(long) / Double(short)).rounded(.up))))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(wantedLong, 8_192),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              image.width > 0, image.height > 0 else { return nil }
        let crop = min(image.width, image.height)
        let square = CGRect(x: (image.width - crop) / 2, y: (image.height - crop) / 2, width: crop, height: crop)
        guard let cropped = image.cropping(to: square) else { return nil }
        let side = min(crop, maximumSide)
        let transparent = ![CGImageAlphaInfo.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space,
                                      bitmapInfo: (transparent ? CGImageAlphaInfo.premultipliedLast
                                                               : CGImageAlphaInfo.noneSkipLast).rawValue)
        else { return nil }
        context.interpolationQuality = .high
        if !transparent {
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        }
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let drawn = context.makeImage() else { return nil }
        let type = transparent ? UTType.png : UTType.jpeg
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil)
        else { return nil }
        let encoding: [CFString: Any] = transparent ? [:] : [kCGImageDestinationLossyCompressionQuality: 0.86]
        CGImageDestinationAddImage(destination, drawn, encoding as CFDictionary)
        guard CGImageDestinationFinalize(destination), output.length > 0 else { return nil }
        return CompanyLogoPhoto(data: output as Data, mimeType: transparent ? "image/png" : "image/jpeg",
                                pixelSide: side)
    }
}

// MARK: - Company logo

/// Owners and admins (the company menu gates the Workspace tab): the current
/// logo or the picked photo, Choose/Change logo and Save logo.
struct CompanyWorkspaceLogoSettingsSection: View {
    let design: LiveDesign
    let companyID: String
    let companyName: String
    let logoURI: String?
    let actions: CompanyWorkspaceAdminActions
    @ObservedObject var store: CompanyWorkspaceAdminStore
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?

    private enum Notice: Equatable {
        case saved, prepareFailed, uploadFailed, forbidden, failed

        var key: CompanyWorkspaceAdminCopy.Key {
            switch self {
            case .saved: .logoSaved
            case .prepareFailed: .logoPrepareFailed
            case .uploadFailed: .logoUploadFailed
            case .forbidden: .policyForbidden
            case .failed: .policyFailed
            }
        }

        var isAlert: Bool { self != .saved }
    }

    private static let faceSide: CGFloat = 64

    @State private var pickerItem: PhotosPickerItem?
    @State private var staged: CompanyLogoPhoto?
    @State private var stagedImage: UIImage?
    @State private var preparing = false
    @State private var saving = false
    @State private var notice: Notice?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var isCurrent: Bool { actions.isCurrent(companyID: companyID) }
    private var busy: Bool { preparing || saving || store.isMutating(companyID: companyID) }

    private func text(_ key: CompanyWorkspaceAdminCopy.Key) -> String {
        CompanyWorkspaceAdminCopy.text(key, locale: design.locale)
    }

    var body: some View {
        Section {
            header
                .listRowBackground(atum.color(.cell, scheme: scheme))
            commands
                .listRowBackground(atum.color(.cell, scheme: scheme))
            if let notice {
                Text(verbatim: text(notice.key))
                    .font(.footnote)
                    .foregroundStyle(atum.color(notice.isAlert ? .danger : .soft, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("company.workspace.logo.notice")
            }
        }
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            Task { await stage(item) }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top, spacing: atum.kit.space(.s3)) {
            face
            VStack(alignment: .leading, spacing: atum.kit.space(.s1)) {
                Text(verbatim: text(.logoTitle))
                    .font(.headline)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: text(.logoBody))
                    .font(.subheadline)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, atum.kit.space(.s1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("company.workspace.logo.section")
    }

    /// The staged photo before it is saved, else the company's current logo.
    @ViewBuilder private var face: some View {
        if let stagedImage {
            Image(uiImage: stagedImage)
                .resizable()
                .scaledToFill()
                .frame(width: Self.faceSide, height: Self.faceSide)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(atum.color(.frame, scheme: scheme), lineWidth: 1))
                .accessibilityHidden(true)
                .accessibilityIdentifier("company.workspace.logo.preview")
        } else {
            CompanyLogo(name: companyName, logoURI: logoURI, size: Self.faceSide,
                        loadMatrixThumbnail: loadMatrixThumbnail)
                .accessibilityIdentifier("company.workspace.logo.current")
        }
    }

    // MARK: Commands

    private var commands: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: atum.kit.space(.s2)))
            : AnyLayout(HStackLayout(spacing: atum.kit.space(.s2)))
        return ViewThatFits(in: .horizontal) {
            layout { pickButton; if staged != nil { saveButton } }
            VStackLayout(spacing: atum.kit.space(.s2)) { pickButton; if staged != nil { saveButton } }
        }
        .padding(.vertical, atum.kit.space(.s1))
    }

    private var pickButton: some View {
        // The picker's label closure is not main-actor isolated: hand it plain values.
        let spacing = atum.kit.space(.s2)
        let showsProgress = preparing
        let title = text(logoURI == nil && staged == nil ? .chooseLogo : .replaceLogo)
        return PhotosPicker(selection: $pickerItem, matching: .images, photoLibrary: .shared()) {
            HStack(spacing: spacing) {
                if showsProgress { ProgressView().controlSize(.small) }
                Text(verbatim: title)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .disabled(busy)
        .accessibilityIdentifier("company.workspace.logo.choose")
    }

    private var saveButton: some View {
        Button {
            save()
        } label: {
            HStack(spacing: atum.kit.space(.s2)) {
                if saving { ProgressView().controlSize(.small) }
                Text(verbatim: text(.saveLogo)).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .disabled(busy)
        .accessibilityIdentifier("company.workspace.logo.save")
    }

    // MARK: Actions

    private func stage(_ item: PhotosPickerItem) async {
        guard isCurrent, !saving else { return }
        preparing = true
        notice = nil
        defer {
            preparing = false
            pickerItem = nil
        }
        let data = try? await item.loadTransferable(type: Data.self)
        guard isCurrent else { return }
        guard let data, let photo = await CompanyLogoPhotoPreparer.prepare(data), let image = UIImage(data: photo.data)
        else {
            if isCurrent {
                staged = nil
                stagedImage = nil
                show(.prepareFailed)
            }
            return
        }
        guard isCurrent else { return }
        staged = photo
        stagedImage = image
    }

    private func save() {
        guard isCurrent, !busy, let staged, let company = try? NativeID(companyID) else { return }
        saving = true
        notice = nil
        Task { await run(staged, company: company) }
    }

    private func run(_ photo: CompanyLogoPhoto, company: NativeID) async {
        defer { saving = false }
        // The task may first run after the sheet's company or session changed.
        guard isCurrent else { return }
        // An upload failure is safe to retry with the same photo: nothing was sent to the company.
        guard let uri = await actions.uploadLogo(photo.data, photo.mimeType) else {
            if isCurrent { show(.uploadFailed) }
            return
        }
        guard isCurrent else { return }
        let outcome = await store.setAvatar(companyID: company, avatarURI: uri,
                                            replacing: actions.roomLogoURI(companyID))
        guard isCurrent else { return }
        switch outcome {
        case let .saved(answer):
            if staged == photo {
                staged = nil
                stagedImage = nil
            }
            actions.onLogoUpdated(companyID, answer.avatarUri)
            show(.saved)
        case .forbidden:
            show(.forbidden)
        case .conflict, .unavailable, .failed:
            show(.failed)
        }
    }

    private func show(_ next: Notice) {
        notice = next
        AccessibilityNotification.Announcement(text(next.key)).post()
    }
}

// MARK: - Channel creation policy

/// Owners and admins, once `/administration` answered: Everyone or Owners &
/// admins. Never drawn on an older server, a refusal or before the read.
struct CompanyWorkspacePolicySettingsSection: View {
    let design: LiveDesign
    let companyID: String
    let actions: CompanyWorkspaceAdminActions
    @ObservedObject var store: CompanyWorkspaceAdminStore

    private enum Notice: Equatable {
        case saved, conflict, forbidden, failed

        var key: CompanyWorkspaceAdminCopy.Key {
            switch self {
            case .saved: .policySaved
            case .conflict: .policyConflict
            case .forbidden: .policyForbidden
            case .failed: .policyFailed
            }
        }

        var isAlert: Bool { self != .saved }
    }

    /// The optimistic choice while its write is in flight; nil shows the Platform's answer.
    @State private var shown: CompanyChannelCreationPolicy?
    @State private var running = false
    @State private var notice: Notice?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var isCurrent: Bool { actions.isCurrent(companyID: companyID) }
    private var busy: Bool { running || store.isMutating(companyID: companyID) }

    private func text(_ key: CompanyWorkspaceAdminCopy.Key) -> String {
        CompanyWorkspaceAdminCopy.text(key, locale: design.locale)
    }

    var body: some View {
        if store.canManagePolicy(companyID: companyID), let policy = store.policy(for: companyID) {
            Section {
                VStack(alignment: .leading, spacing: atum.kit.space(.s2)) {
                    Text(verbatim: text(.policyTitle))
                        .font(.headline)
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .accessibilityAddTraits(.isHeader)
                    picker(current: shown ?? policy.channelCreation)
                }
                .padding(.vertical, atum.kit.space(.s1))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("company.workspace.policy.section")
                .listRowBackground(atum.color(.cell, scheme: scheme))
                if let notice {
                    Text(verbatim: text(notice.key))
                        .font(.footnote)
                        .foregroundStyle(atum.color(notice.isAlert ? .danger : .soft, scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                        .listRowBackground(Color.clear)
                        .accessibilityIdentifier("company.workspace.policy.notice")
                }
            } footer: {
                Text(verbatim: text(.policyHint))
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .accessibilityIdentifier("company.workspace.policy.hint")
            }
            // The Platform's answer wins whenever it arrives.
            .onChange(of: policy) { _, _ in if !running { shown = nil } }
        }
    }

    @ViewBuilder
    private func picker(current: CompanyChannelCreationPolicy) -> some View {
        let selection = Binding(get: { current }, set: { choose($0) })
        let options = Picker(selection: selection) {
            ForEach(CompanyChannelCreationPolicy.allCases, id: \.self) { value in
                Text(verbatim: CompanyWorkspaceAdminCopy.policy(value, locale: design.locale))
                    .tag(value)
                    .accessibilityIdentifier("company.workspace.policy." + value.rawValue)
            }
        } label: {
            Text(verbatim: text(.policyTitle))
        }
        // Two long labels do not fit one segmented row at accessibility sizes.
        if dynamicTypeSize.isAccessibilitySize {
            options
                .pickerStyle(.menu)
                .frame(minHeight: 44)
                .disabled(busy)
                .accessibilityIdentifier("company.workspace.policy.picker")
        } else {
            options
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(minHeight: 44)
                .disabled(busy)
                .accessibilityIdentifier("company.workspace.policy.picker")
        }
    }

    private func choose(_ next: CompanyChannelCreationPolicy) {
        guard isCurrent, !busy, let current = store.policy(for: companyID)?.channelCreation,
              next != (shown ?? current), let company = try? NativeID(companyID) else { return }
        notice = nil
        shown = next
        running = true
        Task {
            defer {
                running = false
                shown = nil
            }
            guard isCurrent else { return }
            let outcome = await store.updateChannelCreationPolicy(companyID: company, policy: next)
            // Saved: the store holds the answer. Refused: roll back to it.
            guard isCurrent else { return }
            switch outcome {
            case .saved: show(.saved)
            case .conflict: show(.conflict)
            case .forbidden: show(.forbidden)
            case .unavailable, .failed: show(.failed)
            }
        }
    }

    private func show(_ next: Notice) {
        notice = next
        AccessibilityNotification.Announcement(text(next.key)).post()
    }
}
