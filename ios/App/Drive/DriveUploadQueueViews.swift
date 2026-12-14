import SwiftUI
import AtumNativeAPI
import AtumDrive

// RD-9 uploads: one compact glass banner over Drive while the queue has
// rows, and the Uploads sheet it opens. Both read `model.uploads` live and
// act only through the model's queue API (retry, cancel, clear).

/// The banner: what the queue is doing in one line, determinate progress
/// for what is in flight, and a tap into Uploads. No rows, no banner.
struct DriveUploadBanner: View {
    let design: LiveDesign
    @Bindable var model: DriveFeatureModel
    let open: () -> Void

    @Environment(\.colorScheme) private var scheme
    private var copy: DriveCopy { DriveCopy(design: design) }
    private var kit: AtumKit { design.kit }
    private var visual: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        let summary = DriveUploadSummary(model.uploads)
        // The queue on screen belongs to this account session.
        let generation = model.writeSessionGeneration
        ZStack {
            if let headline = summary.headline {
                banner(headline, summary: summary, generation: generation)
                    .motionTransition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .motion(.standard, value: summary.headline)
    }

    private func banner(_ headline: DriveUploadSummary.Headline, summary: DriveUploadSummary,
                        generation: UInt64) -> some View {
        HStack(spacing: kit.space(.s3)) {
            Button(action: open) {
                HStack(spacing: kit.space(.s3)) {
                    Image(icon(headline))
                        .font(.title3)
                        .foregroundStyle(tint(headline))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: kit.space(.s1)) {
                        Text(title(headline, summary: summary))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(visual.color(.ink, scheme: scheme))
                            .lineLimit(1)
                        if case .uploading = headline {
                            progress(summary)
                        } else if let detail = detail(headline, summary: summary) {
                            Text(detail)
                                .font(.footnote)
                                .foregroundStyle(visual.color(.soft, scheme: scheme))
                                .lineLimit(2)
                        }
                    }
                    Spacer(minLength: 0)
                    Image(visual.symbol(.chevronRight))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(visual.color(.muted, scheme: scheme))
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint(copy.create(.uploadsTitle))
            .accessibilityIdentifier("drive.uploads.banner.open")
            if headline == .completed {
                // A finished batch: one tap clears it, and the banner goes.
                Button {
                    withMotion(.quick) { model.clearCompletedUploads(expectedGeneration: generation) }
                } label: {
                    Image(visual.symbol(.close))
                        .foregroundStyle(visual.color(.soft, scheme: scheme))
                        .frame(width: kit.phoneControlHeight(.regular), height: kit.phoneControlHeight(.regular))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(copy.close)
                .accessibilityIdentifier("drive.uploads.banner.clear")
            }
        }
        .padding(.leading, kit.space(.s4))
        .padding(.trailing, headline == .completed ? 0 : kit.space(.s4))
        .padding(.vertical, kit.space(.s3))
        .modifier(LiveGlass(design: design, radius: kit.phoneRadius(.lg)))
        .padding(.horizontal, kit.space(.s4))
        .padding(.bottom, kit.space(.s2))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("drive.uploads.banner")
    }

    @ViewBuilder private func progress(_ summary: DriveUploadSummary) -> some View {
        let bytes = copy.byteProgress(sent: summary.activeSentBytes, total: summary.activeTotalBytes)
        if model.connection == .offline {
            Text(copy.create(.uploadPausedOffline))
                .font(.footnote)
                .foregroundStyle(visual.color(.soft, scheme: scheme))
        } else if let fraction = summary.activeFraction {
            ProgressView(value: fraction)
                .tint(visual.color(.ink, scheme: scheme))
                .accessibilityValue(bytes)
            Text(bytes)
                .font(.footnote.monospacedDigit())
                .foregroundStyle(visual.color(.soft, scheme: scheme))
                .lineLimit(1)
        } else {
            Text(copy.uploading)
                .font(.footnote)
                .foregroundStyle(visual.color(.soft, scheme: scheme))
        }
    }

    private func title(_ headline: DriveUploadSummary.Headline, summary: DriveUploadSummary) -> String {
        switch headline {
        case let .uploading(count):
            count == 1 ? copy.create(.uploadingOne) : copy.create(.uploadingCount, ["count": String(count)])
        case let .failed(count):
            count == 1 ? copy.create(.uploadFailedOne) : copy.create(.uploadFailedCount, ["count": String(count)])
        case .completed:
            copy.create(.uploadCompleted)
        }
    }

    private func detail(_ headline: DriveUploadSummary.Headline, summary: DriveUploadSummary) -> String? {
        guard case .failed = headline, summary.hasOfflineFailure else { return nil }
        return copy.create(.uploadPausedOffline)
    }

    private func icon(_ headline: DriveUploadSummary.Headline) -> String {
        switch headline {
        case .uploading: DriveCreateAsset.upload
        case .failed: visual.symbol(.alertCircle)
        case .completed: visual.symbol(.checkCircle)
        }
    }

    private func tint(_ headline: DriveUploadSummary.Headline) -> Color {
        switch headline {
        case .uploading: visual.color(.ink, scheme: scheme)
        case .failed: visual.color(.danger, scheme: scheme)
        case .completed: kit.color(.ok, scheme: scheme)
        }
    }
}

// MARK: - The Uploads sheet

/// Every row in the queue: what is waiting, uploading (live bar and bytes),
/// uploaded, or failed (in plain words), with Retry and Cancel upload per
/// row, Retry all and Cancel all below, and Clear on the uploaded section.
struct DriveUploadQueueSheet: View {
    let design: LiveDesign
    @Bindable var model: DriveFeatureModel
    /// The account generation this sheet was opened in; every control
    /// passes it back, so a sheet left from another account changes nothing.
    let generation: UInt64
    /// "Sign in again": the app's account re-authentication, then the model
    /// reconnects and requeues uploads that stopped for sign-in.
    let reauthenticate: (@MainActor () async -> Bool)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    private var copy: DriveCopy { DriveCopy(design: design) }
    private var kit: AtumKit { design.kit }
    private var visual: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        let summary = DriveUploadSummary(model.uploads)
        let pending = model.uploads.filter { $0.state != .completed }
        let done = model.uploads.filter { $0.state == .completed }
        NavigationStack {
            List {
                if !pending.isEmpty {
                    Section {
                        ForEach(pending) { row($0) }
                    } footer: {
                        if summary.hasOfflineFailure || model.connection == .offline {
                            Text(copy.create(.uploadPausedOfflineDetail))
                        }
                    }
                }
                if !done.isEmpty {
                    Section {
                        ForEach(done) { row($0) }
                    } header: {
                        HStack {
                            Text(copy.create(.uploadCompleted))
                            Spacer()
                            Button(design.text("desktop.common.clear")) {
                                withMotion(.quick) { model.clearCompletedUploads(expectedGeneration: generation) }
                            }
                            .font(.footnote.weight(.semibold))
                            .accessibilityIdentifier("drive.uploads.clearCompleted")
                        }
                        .textCase(nil)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(visual.color(.ground, scheme: scheme).ignoresSafeArea())
            .motion(.quick, value: model.uploads.map(\.id))
            .navigationTitle(copy.create(.uploadsTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(copy.close) { dismiss() }
                        .accessibilityIdentifier("drive.uploads.close")
                }
                if summary.failedCount > 0 || summary.activeCount > 0 {
                    ToolbarItemGroup(placement: .bottomBar) {
                        if summary.failedCount > 0, model.canPerform(.upload) {
                            Button(copy.create(.retryAllUploads)) {
                                model.retryAllFailedUploads(expectedGeneration: generation)
                            }
                            .accessibilityIdentifier("drive.uploads.retryAll")
                        }
                        Spacer()
                        Button(copy.create(.cancelAllUploads), role: .destructive) {
                            Task { await model.cancelAllUploads(expectedGeneration: generation) }
                        }
                        .accessibilityIdentifier("drive.uploads.cancelAll")
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("drive.uploads")
        .onChange(of: model.uploads.isEmpty) { _, empty in
            if empty { dismiss() }
        }
        .onChange(of: model.writeSessionGeneration) { _, current in
            if current != generation { dismiss() }
        }
    }

    private func row(_ item: DriveUploadTaskItem) -> some View {
        DriveUploadRow(design: design, model: model, item: item, generation: generation,
                       reauthenticate: reauthenticate)
            .listRowBackground(visual.color(.cell, scheme: scheme))
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                if item.state != .completed {
                    Button(copy.create(.cancelUpload), role: .destructive) {
                        Task { await model.cancelUpload(id: item.id, expectedGeneration: generation) }
                    }
                }
            }
    }
}

/// One upload: its kind's glyph, its name, and where it is.
private struct DriveUploadRow: View {
    let design: LiveDesign
    @Bindable var model: DriveFeatureModel
    let item: DriveUploadTaskItem
    let generation: UInt64
    let reauthenticate: (@MainActor () async -> Bool)?

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var copy: DriveCopy { DriveCopy(design: design) }
    private var kit: AtumKit { design.kit }
    private var visual: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var soft: Color { visual.color(.soft, scheme: scheme) }

    var body: some View {
        HStack(spacing: kit.space(.s3)) {
            Image(DriveKindFamily.of(name: item.fileName).glyph(design))
                .font(.title2.weight(.light))
                .foregroundStyle(soft)
                .frame(width: kit.space(.s8))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: kit.space(.s1)) {
                Text(verbatim: item.fileName)
                    .font(.body)
                    .foregroundStyle(visual.color(.ink, scheme: scheme))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                    .truncationMode(.middle)
                status
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            controls
        }
        .padding(.vertical, kit.space(.s1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("drive.upload." + item.id.uuidString)
    }

    @ViewBuilder private var status: some View {
        switch item.state {
        case .queued:
            Text(copy.create(.uploadQueued))
                .font(.footnote)
                .foregroundStyle(soft)
        case .uploading:
            if let fraction = DriveUploadSummary.fraction(of: item) {
                let bytes = copy.byteProgress(sent: item.bytesSent, total: item.totalBytes)
                ProgressView(value: fraction)
                    .tint(visual.color(.ink, scheme: scheme))
                    .accessibilityValue(bytes)
                Text(bytes)
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(soft)
            } else {
                Text(copy.uploading)
                    .font(.footnote)
                    .foregroundStyle(soft)
            }
        case .completed:
            Label {
                Text(copy.create(.uploadCompleted))
            } icon: {
                Image(visual.symbol(.checkCircle))
                    .foregroundStyle(kit.color(.ok, scheme: scheme))
            }
            .font(.footnote)
            .foregroundStyle(soft)
        case let .failed(reason):
            VStack(alignment: .leading, spacing: kit.space(.s1)) {
                Text(copy.uploadFailureHeading(reason))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(reason == .offline ? soft : visual.color(.danger, scheme: scheme))
                Text(copy.writeFailure(reason, isUpload: true))
                    .font(.footnote)
                    .foregroundStyle(soft)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("drive.upload.error")
            }
        }
    }

    @ViewBuilder private var controls: some View {
        if case let .failed(reason) = item.state {
            if reason == .unauthenticated {
                Button(copy.signInAgain) { signInAgain() }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .accessibilityIdentifier("drive.upload.signIn")
            } else if model.canPerform(.upload) {
                Button(copy.retryShort) { model.retryUpload(id: item.id, expectedGeneration: generation) }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .accessibilityIdentifier("drive.upload.retry")
            }
        }
        if item.state != .completed {
            Button { Task { await model.cancelUpload(id: item.id, expectedGeneration: generation) } } label: {
                Image(visual.symbol(.close))
                    .foregroundStyle(soft)
                    .frame(width: kit.phoneControlHeight(.regular), height: kit.phoneControlHeight(.regular))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(copy.create(.cancelUpload))
            .accessibilityIdentifier("drive.upload.cancel")
        }
    }

    /// Re-authenticates the account (not just a reconnect, which can hand
    /// back the same client), then the model requeues this account's
    /// sign-in failures. Nothing happens for a sheet from another account.
    private func signInAgain() {
        guard model.writeSessionGeneration == generation else { return }
        let renew = reauthenticate
        Task { await model.reauthenticate(renewing: { await renew?() ?? false }) }
    }
}
