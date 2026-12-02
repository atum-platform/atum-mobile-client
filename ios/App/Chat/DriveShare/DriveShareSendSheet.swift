import AtumNativeAPI
import SwiftUI

/// Send one Drive file to a two-person chat (identity-forward/1 send parity).
/// "Share access" is the default (owner, 12-03): live, revocable access the
/// recipient opens from your Drive. "Send a copy" sends the bytes as an
/// ordinary file. Each choice says what it means at the moment of choosing,
/// including that anything the other person saves stays with them (§2).
struct DriveShareSendSheet: View {
    enum Mode: Hashable { case shareAccess, sendCopy }

    let item: DriveItem
    let host: DriveShareHost
    let design: LiveDesign
    let localFile: () async throws -> URL

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var mode = Mode.shareAccess
    @State private var query = ""

    private var copy: DriveShareCopy { DriveShareCopy(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker(selection: $mode) {
                        Text(verbatim: copy.shareAccess).tag(Mode.shareAccess)
                        Text(verbatim: copy.sendCopy).tag(Mode.sendCopy)
                    } label: {
                        EmptyView()
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("driveShare.mode")
                    Text(verbatim: mode == .shareAccess ? copy.shareAccessNote : copy.sendCopyNote)
                        .font(.footnote)
                        .foregroundStyle(kit.color(.ink3, scheme: scheme))
                }
                Section {
                    let targets = host.targets(matching: query)
                    if targets.isEmpty {
                        Text(verbatim: copy.empty)
                            .foregroundStyle(kit.color(.ink3, scheme: scheme))
                    }
                    ForEach(targets) { target in
                        row(target)
                    }
                }
            }
            .searchable(text: $query, prompt: Text(verbatim: copy.search))
            .navigationTitle(Text(verbatim: copy.sendTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(copy.cancel) { dismiss() }
                }
            }
        }
        .accessibilityIdentifier("driveShare.sheet")
    }

    @ViewBuilder private func row(_ target: DriveShareHost.Target) -> some View {
        let state = host.sendState(itemID: item.id, roomID: target.id)
        let blocked = mode == .shareAccess && target.isEncrypted != false
        VStack(alignment: .leading, spacing: kit.space(.s1)) {
            HStack(spacing: kit.space(.s3)) {
                Text(verbatim: target.name)
                    .font(.body)
                    .foregroundStyle(kit.color(.ink, scheme: scheme))
                    .lineLimit(1)
                Spacer(minLength: kit.space(.s2))
                switch state {
                case .sending:
                    Text(verbatim: copy.sending)
                        .font(.subheadline)
                        .foregroundStyle(kit.color(.ink3, scheme: scheme))
                case .shared:
                    Text(verbatim: copy.sent)
                        .font(.subheadline)
                        .foregroundStyle(kit.color(.ink3, scheme: scheme))
                case .alreadyShared:
                    Text(verbatim: copy.alreadyShared)
                        .font(.subheadline)
                        .foregroundStyle(kit.color(.ink3, scheme: scheme))
                case .idle, .failed, .retryLater:
                    Button {
                        Task { await send(to: target) }
                    } label: {
                        Text(verbatim: state == .idle ? copy.send : copy.retry)
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                    .disabled(blocked)
                    .accessibilityIdentifier("driveShare.send." + target.id)
                }
            }
            if blocked, target.isEncrypted == true {
                Text(verbatim: copy.shareAccessEncrypted)
                    .font(.caption)
                    .foregroundStyle(kit.color(.ink3, scheme: scheme))
            } else if state == .failed || state == .retryLater {
                Text(verbatim: copy.failed)
                    .font(.caption)
                    .foregroundStyle(kit.color(.danger, scheme: scheme))
            }
        }
    }

    private func send(to target: DriveShareHost.Target) async {
        switch mode {
        case .shareAccess:
            await host.shareAccess(itemID: item.id, name: item.name, to: target)
        case .sendCopy:
            await host.sendCopy(itemID: item.id, name: item.name, mimetype: item.mimeType, size: item.size,
                                localFile: localFile, to: target)
        }
    }
}
