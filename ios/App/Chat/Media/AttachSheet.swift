import AtumChat
import SwiftUI

/// The composer's `+` menu (REQ-2026-12-06-02): one native SwiftUI `Menu`
/// for every chat kind, so it opens from the `+` itself and the system
/// draws its glass, its Dynamic Type and its VoiceOver rotor.
///
/// - Section A, when the app's manifest places routes in the composer
///   (desktop's app-DM "+" menu): the direct-intake row first when the
///   provider owns native setup, then each route in manifest order with its
///   manifest glyph (`AppPanelGlyph`) and its label in the app language.
///   Nothing here names an app: every row comes from the manifest.
/// - Section B, in every chat (REQ-COMPOSER-UNIFIED-PLUS-01, app chats
///   included, below a divider when Section A is drawn): Photos (the system photo picker)
///   and Files (the file importer). Both are disabled when the tray is full.
///   The room's capability (REQ-BOT-API-PHOTOS-ONLY-01) greys out what it
///   cannot stage and never hides it: a Bot API app chat greys out Files, a
///   closed chat (company DM, legacy-turn or unresolved app) greys out both,
///   and the reason heads the section.
///   The board's Drive and Website destinations need phone flows that do
///   not exist yet (spec F8), so they are not drawn.
///
/// Photos and Files ask the chat screen's `ChatMediaPresenter`, which raises
/// the screen's own picker (`ChatMediaPickers`) one turn after the menu has
/// closed (REQ-COMPOSER-ATTACH-PASTE-FIX-01).
struct AttachMenuContent: View {
    /// One of the app's composer actions.
    struct AppAction: Identifiable {
        /// The route id; it also names the item (`chat.attach.app.<id>`).
        let id: String
        /// Already in the app language (`AppBotComposerAction.localizedLabel`).
        let label: String
        /// The manifest's glyph name, drawn as the app panel draws it.
        let icon: String
        let run: () -> Void
    }

    let design: LiveDesign
    let appActions: [AppAction]
    /// What the room stages (`ChatAttachmentCapability.scope`).
    let scope: MediaAttachmentIntakeScope
    /// Why some choices are greyed out, in the app language; nil for none.
    let reason: String?
    /// `ComposerRules.addMenuOffersFiles`: true for every chat kind today.
    let offersFiles: Bool
    let isFull: Bool
    let openPhotos: () -> Void
    let openFiles: () -> Void

    var body: some View {
        if !appActions.isEmpty {
            Section {
                ForEach(appActions) { action in
                    Button(action: action.run) {
                        Label {
                            Text(verbatim: action.label)
                        } icon: {
                            Image(AppPanelGlyph.asset(action.icon, design: design))
                        }
                    }
                    .accessibilityIdentifier("chat.attach.app." + action.id)
                }
            }
        }
        if offersFiles {
            Section {
                Button(action: openPhotos) {
                    Label(ChatCopy.text(design, ChatCopy.Key.photo),
                          image: design.symbol(AtumGlyph.photo.rawValue))
                }
                .disabled(isFull || !scope.admitsPhotos)
                .accessibilityIdentifier("chat.attach.photos")
                Button(action: openFiles) {
                    Label(design.text("desktop.atum.workspace.launcherFiles"),
                          image: design.symbol(AtumGlyph.folder.rawValue))
                }
                .disabled(isFull || !scope.admitsFiles)
                .accessibilityIdentifier("chat.attach.files")
            } header: {
                if let reason {
                    Text(verbatim: reason)
                }
            }
        }
    }
}
