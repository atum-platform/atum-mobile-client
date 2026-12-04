import AtumChat
import PhotosUI
import SwiftUI

/// FlowPhone3 › Attach: one glass half sheet, recent photos first.
///
/// - A one-row strip of the latest photos: the system's compact photo picker,
///   so it needs no photo-library permission. A tap attaches that photo and
///   closes the sheet.
/// - Under it, 60 pt `surface` circles with `shadow-1`, a light glyph and a
///   `.footnote` label: Photos (the full picker) and Files (the file
///   importer). An app chat has the app's own composer actions instead
///   (desktop's app-DM "+" menu), four to a row, each with its manifest glyph.
///   The board's Drive and Website destinations need phone flows that do not
///   exist yet (spec F8), so they are not drawn.
/// - When attachments are closed for this chat, its reason replaces both.
struct AttachSheet: View {
    /// One of the app's composer actions.
    struct AppAction: Identifiable {
        /// The route id; it also names the button (`chat.attach.app.<id>`).
        let id: String
        let label: String
        /// The manifest's glyph name, drawn as the app panel draws it.
        let icon: String
        let run: () -> Void
    }

    /// At most this many app actions to a row (four 72 pt columns and their
    /// gaps fit the narrowest phone's sheet).
    private static let appActionsPerRow = 4

    let design: LiveDesign
    let appActions: [AppAction]
    let closedReason: String?
    /// App-bot chats take no files; their sheet holds the app's actions only.
    let offersFiles: Bool
    let isFull: Bool
    let photo: (PhotosPickerItem) -> Void
    let openPhotos: () -> Void
    let openFiles: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var pick: PhotosPickerItem?

    private var kit: AtumKit { design.kit }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                if let closedReason {
                    Text(verbatim: closedReason)
                        .font(.subheadline)
                        .foregroundStyle(kit.color(.ink3, scheme: scheme))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 24)
                        .accessibilityIdentifier("chat.attachments.closed")
                } else if offersFiles {
                    PhotosPicker(selection: $pick, matching: .images, preferredItemEncoding: .compatible) {
                        EmptyView()
                    }
                    .photosPickerStyle(.compact)
                    .photosPickerDisabledCapabilities([.selectionActions, .collectionNavigation, .search])
                    .photosPickerAccessoryVisibility(.hidden, edges: .all)
                    .frame(height: 84)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(.horizontal, 16)
                    .disabled(isFull)
                    .accessibilityIdentifier("chat.attach.recent")
                }
                HStack(alignment: .top, spacing: 24) {
                    if closedReason == nil && offersFiles {
                        destination(design.symbol(AtumGlyph.photo.rawValue), ChatCopy.text(design, ChatCopy.Key.photo),
                                    id: "chat.attach.photos") { openPhotos() }
                        destination(design.symbol(AtumGlyph.folder.rawValue),
                                    design.text("desktop.atum.workspace.launcherFiles"),
                                    id: "chat.attach.files") { openFiles() }
                    }
                    if !appActions.isEmpty {
                        VStack(spacing: kit.space(.s4)) {
                            ForEach(appActionRows.indices, id: \.self) { row in
                                HStack(alignment: .top, spacing: kit.space(.s6)) {
                                    ForEach(appActionRows[row]) { action in
                                        destination(AppPanelGlyph.asset(action.icon, design: design), action.label,
                                                    id: "chat.attach.app." + action.id) { action.run() }
                                            .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : 72)
                                    }
                                }
                            }
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("chat.attach.app")
                    }
                }
                .disabled(isFull && appActions.isEmpty)
            }
            .padding(.top, 22)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .onChange(of: pick) { _, item in
            guard let item else { return }
            pick = nil
            dismiss()
            photo(item)
        }
        .presentationDetents(dynamicTypeSize.isAccessibilitySize
                             ? [.medium, .large]
                             : [.height(height), .medium, .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(44)
    }

    private var appActionRows: [[AppAction]] {
        let perRow = dynamicTypeSize.isAccessibilitySize ? 2 : Self.appActionsPerRow
        return stride(from: 0, to: appActions.count, by: perRow).map {
            Array(appActions[$0..<min($0 + perRow, appActions.count)])
        }
    }

    /// One row of destinations, or the closed line, at 170 pt; the recent
    /// photos strip adds 66; each further row of app actions adds 110.
    private var height: CGFloat {
        let base: CGFloat = closedReason == nil && offersFiles ? 236 : 170
        return base + CGFloat(max(0, appActionRows.count - 1)) * 110
    }

    private func destination(_ asset: String, _ label: String, id: String,
                             action: @escaping () -> Void) -> some View {
        Button {
            dismiss()
            // The picker or importer can only present once this sheet is gone.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                action()
            }
        } label: {
            VStack(spacing: 6) {
                Image(asset)
                    .font(.system(size: 22))
                    .foregroundStyle(kit.color(.ink, scheme: scheme))
                    .frame(width: 60, height: 60)
                    .background(kit.color(.surface, scheme: scheme), in: Circle())
                    .atumKitElevation(.one, in: Circle())
                Text(verbatim: label)
                    .font(.footnote)
                    .foregroundStyle(kit.color(.ink2, scheme: scheme))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 2)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(minWidth: 64)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}
