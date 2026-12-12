import AtumChat
import AtumDesign
import AtumNativeAPI
import PhotosUI
import SwiftUI
/** Preserve user-visible identity, state and recovery behavior across connection changes. */
/// "changing names and avatar here should happen inline - like desktop").
/// Tapping the photo picks a new one (or removes it) and frames it in a crop
/// screen before anything is written; tapping the name edits it
/// in place and saves on Return, when the field loses focus, or when the screen
/// goes away. The public handle stays read-only. Writes go through
/// `AccountActions`, which use the SDK's own-profile calls; this view never
/// talks to the network itself, and what is written when is decided by
/// `AccountProfileEditor`.
struct AccountProfileHeader: View {
    let design: LiveDesign
    let presentation: AccountPresentation
    let actions: AccountActions
    var identifierPrefix = "account.profile"
    /// What the header sits on, so the photo badge's ring reads as a cut-out.
    var background: AtumColorRole = .ground
    /// Account's own page lists the handle as its own row instead.
    var showsHandle = true
    /// Off for the Settings profile card, which opens Account, where the
    /// name and photo are edited.
    var editable = true
    var avatarSize: CGFloat = 64

    @Environment(\.colorScheme) private var scheme
    @FocusState private var nameFocused: Bool
    @State private var editor = AccountProfileEditor()
    @State private var photoItem: PhotosPickerItem?
    @State private var art: AtumAvatarArt?
    /// The photo chosen here, shown until the saved avatar's thumbnail lands.
    @State private var pendingArt: AtumAvatarArt?

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }
    private var editsName: Bool { editable && actions.saveProfileName != nil }
    private var editsPhoto: Bool { editable && actions.saveProfilePhoto != nil }
    private var hasPhoto: Bool { presentation.avatarURL != nil }
    private var photoBusy: Bool { editor.photoStatus == .uploading || editor.photoStatus == .opening }
    /// The name the profile holds; empty when there is none (or only the
    /// Matrix ID standing in for one), so the field shows its placeholder
    /// instead of pretending an ID is a name.
    private var savedName: String { presentation.profileName ?? "" }
    /// Desktop's word for someone with no name and no handle ("Atum user").
    private var unnamed: String { design.text("src.matrix.conversation-copy.copies.unnamed") }
    private var shownName: String { presentation.name(unnamed: unnamed) }
    /// The directory @handle under the name. Editing the name shows it while
    /// one is known, since the field may then be empty; otherwise only when it
    /// adds something to the name. Never the Matrix ID.
    private var handleLine: String? {
        guard showsHandle else { return nil }
        return editsName ? presentation.publicHandle : presentation.handleLine(unnamed: unnamed)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: kit.space(.s2)) {
            identity
            if let status {
                Text(status.text)
                    .font(.footnote)
                    .foregroundStyle(atum.color(status.isError ? .danger : .soft, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(identifierPrefix + ".status")
            }
        }
        .onAppear { editor.seed(savedName, isEditing: nameFocused) }
        .onChange(of: savedName) { _, name in editor.seed(name, isEditing: nameFocused) }
        .onChange(of: nameFocused) { _, focused in
            if !focused { Task { await commitName(.focusLost) } }
        }
        // Back, Close or a pushed page can end the edit without the field ever
        // losing focus. Committing is idempotent, so this never writes twice.
        .onDisappear { Task { await commitName(.disappear) } }
        .onChange(of: status) { _, status in
            // Errors are said aloud: they appear below a field VoiceOver is not on.
            if let status, status.isError {
                AccessibilityNotification.Announcement(status.text).post()
            }
        }
        // The library and the crop screen are presented from the header, a
        // host that outlives the photo menu (see `AccountProfileEditor`).
        .photosPicker(isPresented: Bindable(editor).isChoosingPhoto, selection: $photoItem,
                      matching: .images)
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task { await openPhoto(item) }
        }
        .atumFullScreenCover(item: Binding(get: { editor.crop },
                                           set: { if $0 == nil { editor.cancelCrop() } })) { crop in
            AccountPhotoCropScreen(design: design, crop: crop,
                                   identifierPrefix: identifierPrefix + ".photoCrop",
                                   cancel: { editor.cancelCrop() },
                                   use: { rect in useCrop(rect) })
        }
        .task(id: ThumbnailRequest(uri: presentation.avatarURL, size: avatarSize)) {
            await loadThumbnail()
        }
    }

    /// Photo, name and handle. Read-only, the block is one heading with a
    /// combined label; editable, the name field is the heading and the photo
    /// and the handle stay their own elements.
    @ViewBuilder private var identity: some View {
        let row = HStack(spacing: kit.space(.s4)) {
            avatarControl
            VStack(alignment: .leading, spacing: kit.space(.s1)) {
                nameControl
                if let handleLine {
                    Text(verbatim: handleLine)
                        .font(.subheadline)
                        .foregroundStyle(editable ? atum.color(.soft, scheme: scheme)
                                                  : atum.kitColor(.ink3, scheme: scheme))
                        .accessibilityIdentifier(identifierPrefix + ".handle")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: editable ? 72 : avatarSize + 8)
        if editsName || editsPhoto {
            row
        } else {
            row
                .accessibilityElement(children: .ignore)
                .accessibilityLabel([shownName, handleLine]
                    .compactMap { $0 }.joined(separator: ", "))
                .accessibilityAddTraits(.isHeader)
        }
    }

    // MARK: Photo

    @ViewBuilder private var avatarControl: some View {
        let avatar = avatarImage
        if !editsPhoto {
            avatar
                .accessibilityHidden(true)
        } else if hasPhoto || pendingArt != nil {
            Menu {
                // A plain button: the picker itself lives on the header.
                Button {
                    editor.choosePhoto()
                } label: {
                    Label(copy("desktop.atum.account.changePhoto"), image: atum.symbol(.photo))
                }
                .accessibilityIdentifier(identifierPrefix + ".photo.change")
                Button(role: .destructive) {
                    Task { await savePhoto(nil) }
                } label: {
                    Label(copy("desktop.atum.account.removePhoto"), image: atum.symbol(.trash))
                }
                .accessibilityIdentifier(identifierPrefix + ".photo.remove")
            } label: {
                avatar
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .disabled(photoBusy)
            .accessibilityLabel(copy("desktop.atum.account.changePhoto"))
            .accessibilityIdentifier(identifierPrefix + ".photo")
        } else {
            Button {
                editor.choosePhoto()
            } label: {
                avatar
            }
            // In a List row a default-style button claims the whole row, so a
            // tap on the name would open the picker.
            .buttonStyle(.borderless)
            .disabled(photoBusy)
            .accessibilityLabel(copy("desktop.atum.account.changePhoto"))
            .accessibilityIdentifier(identifierPrefix + ".photo")
        }
    }

    private var avatarImage: some View {
        AtumAvatar(kind: .person, name: shownName, art: pendingArt ?? art,
                   size: avatarSize)
            .opacity(photoBusy ? 0.5 : 1)
            .overlay {
                if photoBusy {
                    ProgressView().tint(atum.color(.ink, scheme: scheme))
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if editsPhoto, !photoBusy {
                    Image(atum.symbol(.photo))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .frame(width: 24, height: 24)
                        .background(atum.color(.cell, scheme: scheme), in: Circle())
                        .overlay(Circle().stroke(atum.color(background, scheme: scheme), lineWidth: 2))
                        .offset(x: 4, y: 4)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
    }

    /// The phone re-encodes whatever the library hands over, so there is no
    /// format to get wrong: a photo that cannot be opened is said to be
    /// unreadable, and only a photo still over 2 MB after shrinking is too large.
    /// Clearing the selection afterwards lets the same photo be picked again.
    private func openPhoto(_ item: PhotosPickerItem) async {
        defer { photoItem = nil }
        editor.photoChoiceStarted()
        guard let data = try? await item.loadTransferable(type: Data.self),
              let crop = await AccountPhotoCrop.open(data) else {
            editor.photoUnreadable()
            return
        }
        editor.photoOpened(crop)
    }

    /// "Use photo": the only path from the crop screen to a write.
    private func useCrop(_ rect: CGRect) {
        guard let photo = editor.confirmCrop(rect) else { return }
        Task { await savePhoto(photo) }
    }

    private func savePhoto(_ photo: AccountProfilePhoto?) async {
        guard let save = actions.saveProfilePhoto,
              await editor.savePhoto(photo, save: save) == .saved else { return }
        if let photo {
            pendingArt = await AtumAvatarArt.load(
                data: photo.data, pixelSide: AtumAvatar.thumbnailPixelSide(for: avatarSize))
        } else {
            pendingArt = nil
            art = nil
        }
    }

    private struct ThumbnailRequest: Equatable {
        let uri: String?
        let size: CGFloat
    }

    private func loadThumbnail() async {
        guard let uri = presentation.avatarURL, let load = actions.loadAvatarThumbnail else {
            art = nil
            return
        }
        let side = AtumAvatar.thumbnailPixelSide(for: avatarSize)
        guard let data = await load(uri, side), !Task.isCancelled,
              let loaded = await AtumAvatarArt.load(data: data, pixelSide: side),
              !Task.isCancelled else { return }
        art = loaded
        pendingArt = nil
    }

    // MARK: Name

    @ViewBuilder private var nameControl: some View {
        if editsName {
            HStack(spacing: kit.space(.s2)) {
                TextField(copy("src.matrix.profile-copy.copies.displayName"),
                          text: Binding(get: { editor.draft }, set: { editor.edit($0) }),
                          axis: .vertical)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 44)
                    .lineLimit(1...3)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .textContentType(.name)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .focused($nameFocused)
                    .disabled(editor.nameStatus == .saving)
                    .onSubmit { Task { await commitName(.submit) } }
                    .accessibilityLabel(copy("src.matrix.profile-copy.copies.displayName"))
                    .accessibilityHint(copy("src.matrix.profile-copy.copies.displayNameHint"))
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier(identifierPrefix + ".name")
                if editor.nameStatus == .saving {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityHidden(true)
                } else if !nameFocused {
                    Image(atum.symbol(.pencil))
                        .font(.footnote)
                        .foregroundStyle(atum.color(.muted, scheme: scheme))
                        .accessibilityHidden(true)
                        .onTapGesture { nameFocused = true }
                }
            }
        } else {
            Text(verbatim: shownName)
                .font(editable ? .headline : .body.weight(.semibold))
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .lineLimit(3)
        }
    }

    /// Writes (or declines to write) what the field holds. After Return, a name
    /// that cannot be saved keeps the keyboard up so it can be fixed.
    private func commitName(_ trigger: AccountProfileEditor.Trigger) async {
        guard let save = actions.saveProfileName else { return }
        let outcome = await editor.commit(trigger, save: save)
        if trigger == .submit, outcome == .required || outcome == .rejected {
            nameFocused = true
        }
    }

    // MARK: Status

    private struct Status: Equatable {
        let text: String
        let isError: Bool
    }

    private var status: Status? {
        switch editor.nameStatus {
        case .required:
            return Status(text: AccountSettingsCopy.text(.nameRequired, design: design), isError: true)
        case .rejected, .failed:
            // A name outside the rule gets the same words the desktop uses for
            // a name that could not be saved.
            return Status(text: copy("src.matrix.profile-copy.copies.nameFailed"), isError: true)
        case .idle, .saving:
            break
        }
        switch editor.photoStatus {
        case .opening:
            return Status(text: copy("src.matrix.assistant-card.photo-crop-copy.copies.loading"), isError: false)
        case .uploading:
            return Status(text: copy("desktop.atum.account.photoUploading"), isError: false)
        case .unreadable:
            return Status(text: copy("src.matrix.assistant-card.copy.assistantCardCopies.photoError"),
                          isError: true)
        case .tooLarge:
            return Status(text: copy("desktop.atum.account.photoTooLarge"), isError: true)
        case .failed:
            return Status(text: copy("desktop.atum.account.photoFailed"), isError: true)
        case .idle:
            return nil
        }
    }

    private func copy(_ key: String) -> String {
        design.text(key)
    }
}

// MARK: - Crop

/// "Crop photo": the picked photo under a circle, moved with a finger and
/// zoomed with a pinch, a double tap or the Zoom slider, like the system's own
/// "Move and Scale". Cancel writes nothing; Use photo hands back the square
/// under the circle, in the photo's pixels.
struct AccountPhotoCropScreen: View {
    let design: LiveDesign
    let crop: AccountPhotoCrop
    var identifierPrefix = "account.profile.photoCrop"
    let cancel: () -> Void
    let use: (CGRect) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var geometry: AvatarCropGeometry
    @State private var drag: DragStart?
    @State private var pinch: AvatarCropGeometry?

    private struct DragStart {
        let center: CGPoint
        let translation: CGSize
    }

    init(design: LiveDesign, crop: AccountPhotoCrop, identifierPrefix: String = "account.profile.photoCrop",
         cancel: @escaping () -> Void, use: @escaping (CGRect) -> Void) {
        self.design = design
        self.crop = crop
        self.identifierPrefix = identifierPrefix
        self.cancel = cancel
        self.use = use
        _geometry = State(initialValue: AvatarCropGeometry(pixelSize: crop.pixelSize))
    }

    private var kit: AtumKit { design.kit }

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                cropArea(size: proxy.size)
            }
            .background(Color.black)
            .safeAreaInset(edge: .bottom) { zoomControl }
            .navigationTitle(copy("title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(copy("cancel"), action: cancel)
                        .accessibilityIdentifier(identifierPrefix + ".cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(copy("use")) { use(geometry.cropRect) }
                        .accessibilityIdentifier(identifierPrefix + ".use")
                }
            }
            .accessibilityAction(.escape, cancel)
        }
        // A photo is framed on black, as in Photos; this applies to the cover only.
        .preferredColorScheme(.dark)
    }

    private func cropArea(size: CGSize) -> some View {
        let viewport = max(1, min(size.width, size.height) - 2 * kit.space(.s4))
        let centre = CGPoint(x: size.width / 2, y: size.height / 2)
        let frame = geometry.imageFrame(viewport: viewport, around: centre)
        let circle = CGRect(x: centre.x - viewport / 2, y: centre.y - viewport / 2,
                            width: viewport, height: viewport)
        return ZStack {
            Image(decorative: crop.image, scale: 1)
                .resizable()
                .interpolation(.high)
                .frame(width: frame.width, height: frame.height)
                .position(x: frame.midX, y: frame.midY)
            // Dims what will be cut away, leaving the circle clear.
            Path { path in
                path.addRect(CGRect(origin: .zero, size: size))
                path.addEllipse(in: circle)
            }
            .fill(Color.black.opacity(0.6), style: FillStyle(eoFill: true))
            Circle()
                .stroke(Color.white.opacity(0.8), lineWidth: 1)
                .frame(width: viewport, height: viewport)
                .position(centre)
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .contentShape(Rectangle())
        .gesture(SimultaneousGesture(dragGesture(viewport: viewport),
                                     pinchGesture(viewport: viewport, centre: centre)))
        .onTapGesture(count: 2) {
            withMotion(.standard, reduceMotion: reduceMotion) {
                geometry.setZoom(geometry.zoom > 1 ? 1 : min(2, geometry.maximumZoom))
            }
        }
        .accessibilityElement()
        .accessibilityLabel(copy("position"))
        .accessibilityAddTraits(.isImage)
        .accessibilityScrollAction { edge in
            switch edge {
            case .top: geometry.nudge(dx: 0, dy: -1)
            case .bottom: geometry.nudge(dx: 0, dy: 1)
            case .leading: geometry.nudge(dx: -1, dy: 0)
            case .trailing: geometry.nudge(dx: 1, dy: 0)
            }
        }
        .accessibilityIdentifier(identifierPrefix + ".area")
    }

    private func dragGesture(viewport: CGFloat) -> some Gesture {
        DragGesture()
            .onChanged { value in
                // A pinch moves the photo itself; the drag picks up afterwards
                // from wherever the pinch left it.
                guard pinch == nil else {
                    drag = nil
                    return
                }
                let start = drag ?? DragStart(center: geometry.center, translation: value.translation)
                drag = start
                geometry.pan(from: start.center,
                             by: CGSize(width: value.translation.width - start.translation.width,
                                        height: value.translation.height - start.translation.height),
                             viewport: viewport)
            }
            .onEnded { _ in drag = nil }
    }

    private func pinchGesture(viewport: CGFloat, centre: CGPoint) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let start = pinch ?? geometry
                pinch = start
                geometry.pinch(from: start, magnification: value.magnification,
                               anchor: CGSize(width: value.startLocation.x - centre.x,
                                              height: value.startLocation.y - centre.y),
                               viewport: viewport)
            }
            .onEnded { _ in
                pinch = nil
                drag = nil
            }
    }

    @ViewBuilder private var zoomControl: some View {
        // A photo too small to zoom into has nothing to slide.
        if geometry.maximumZoom > 1 {
            Slider(value: Binding(get: { geometry.zoom }, set: { geometry.setZoom($0) }),
                   in: 1...geometry.maximumZoom) {
                Text(copy("zoom"))
            }
            .accessibilityIdentifier(identifierPrefix + ".zoom")
            .padding(.horizontal, kit.space(.s6))
            .padding(.vertical, kit.space(.s4))
        }
    }

    private func copy(_ key: String) -> String {
        design.text("src.matrix.assistant-card.photo-crop-copy.copies." + key)
    }
}
