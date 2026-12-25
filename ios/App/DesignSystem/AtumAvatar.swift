import AtumChat
import AtumNativeAPI
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import SwiftUI
import UIKit

/// The semantic identity of an avatar. The kind decides the frame
/// (`AvatarShapePolicy`, Atum Kit STYLE §5): apps are squircles, every other
/// face is a circle.
typealias AtumAvatarKind = AvatarKind

/// One face treatment for every app surface, drawn to the Kit.
///
/// `art` is an already-decoded thumbnail (`AtumAvatarArt.decode`). This view
/// intentionally has no URL or loader API: Matrix and catalog clients own
/// their fetch, caching and 3x thumbnail requests, then hand the result to the
/// renderer. The image fills the frame edge to edge. Without art:
/// - Atum (the main assistant) wears its real logo on the dark brand tile,
///   as the desktop's `AtumAssistantAvatar` `brand` does (`AtumBrandTile`
///   `.avatar`, 70%; `.avatarInset`, 64%, where `\.atumAvatarBrandInset` is
///   set: Home's chat-list rows, the desktop's `roster-conversations.tsx`);
/// - everyone else is the Kit monogram: the grey `monogram` gradient with a
///   white semibold initial. A photo that has not loaded (or never loads) shows
///   the monogram too, so no face is ever left blank.
/// App tiles carry a 0.5 pt `line` edge so a white icon reads on the page.
struct AtumAvatar: View {
    /// What to draw when there is no decoded image yet. Both draw the Kit
    /// monogram (gap spec §1: a blank `.neutral` face left Andy empty forever
    /// when the photo failed); the case stays so call sites keep saying which
    /// rows expect a photo.
    enum Placeholder: Equatable {
        case monogram
        case neutral
    }

    let kind: AtumAvatarKind
    let name: String
    let art: AtumAvatarArt?
    /// A named assistant's coloured shape, drawn when it has no photo
    /// (desktop `at/assistant-avatar.tsx`: photo, brand, mark, initial).
    let mark: AgentMark?
    let placeholder: Placeholder
    private let baseSize: CGFloat
    @ScaledMetric private var scaledSize: CGFloat
    @Environment(\.atum) private var atum
    @Environment(\.atumKit) private var kit
    @Environment(\.colorScheme) private var scheme
    @Environment(\.atumAvatarBrandInset) private var brandInset
    @Environment(\.atumAvatarSurface) private var surface

    init(kind: AtumAvatarKind, name: String, art: AtumAvatarArt? = nil,
         mark: AgentMark? = nil, placeholder: Placeholder = .monogram, size: CGFloat) {
        self.kind = kind
        self.name = name
        self.art = art
        self.mark = mark
        self.placeholder = placeholder
        baseSize = size
        _scaledSize = ScaledMetric(wrappedValue: size, relativeTo: .body)
    }

    var body: some View {
        Group {
            if let kit = kit ?? atum?.kit {
                face(kit: kit)
                    .frame(width: size, height: size)
                    .clipShape(shape)
                    .overlay {
                        // The hairline edge is an app tile's (a white icon on the page), never a person's.
                        if kind == .app {
                            shape.strokeBorder(kit.color(.line, scheme: scheme), lineWidth: 0.5)
                        }
                    }
            }
        }
        .accessibilityHidden(true)
    }

    /// S6 caps every prescribed face at roughly 135% of its base size (the
    /// 52 pt Home face therefore never exceeds 72 pt). An environment limit
    /// around a `@ScaledMetric` does not cap its already-resolved value, so
    /// the bound is explicit.
    private var size: CGFloat { Self.cappedPointSize(base: baseSize, scaled: scaledSize) }

    private var shape: RoundedRectangle { Self.shape(for: kind, size: size, surface: surface) }

    /// The same mask on a surface: Team Space draws every face as the app squircle.
    static func shape(for kind: AtumAvatarKind, size: CGFloat, surface: AvatarSurface) -> RoundedRectangle {
        RoundedRectangle(
            cornerRadius: CGFloat(AvatarShapePolicy.cornerRadius(for: kind, side: Double(size), surface: surface)),
            style: AvatarShapePolicy.frame(for: kind, surface: surface) == .circle ? .circular : .continuous)
    }

    /// The outer mask for a face of `kind` (`AvatarShapePolicy`): a true
    /// circle (circular corners at half the side) or the continuous app tile.
    static func shape(for kind: AtumAvatarKind, size: CGFloat) -> RoundedRectangle {
        RoundedRectangle(
            cornerRadius: CGFloat(AvatarShapePolicy.cornerRadius(for: kind, side: Double(size))),
            style: AvatarShapePolicy.frame(for: kind) == .circle ? .circular : .continuous)
    }

    /// The mask for approved local artwork rendered outside this view (the
    /// Founder raven is a person's face, so a circle).
    static func shape(size: CGFloat) -> RoundedRectangle { shape(for: .person, size: size) }

    static func cappedPointSize(base: CGFloat, scaled: CGFloat) -> CGFloat {
        min(scaled, base * 1.35)
    }

    /// Sources use this to request the required 3x face thumbnail before
    /// decoding it into `image`; the renderer never starts a network request.
    static func thumbnailPixelSide(for pointSize: CGFloat) -> Int {
        Int((pointSize * 3).rounded(.up))
    }

    /// What the face draws, in desktop's order: the photo, Atum's logo on its
    /// brand tile, an assistant's mark, then the initial. An app never wears a
    /// mark.
    enum Treatment: Equatable {
        case image
        case brand
        case mark(AgentMark)
        case monogram(String)
    }

    static func treatment(kind: AtumAvatarKind, hasArt: Bool, mark: AgentMark?,
                          name: String) -> Treatment {
        switch AvatarFacePolicy.face(hasImage: hasArt, name: name) {
        case .image: return .image
        case let .monogram(value):
            if kind == .atum { return .brand }
            if let mark, kind != .app { return .mark(mark) }
            return .monogram(value)
        }
    }

    /// The mark's side over the face's (desktop: `size-[62%]` in a roster row).
    static let markScale: CGFloat = 0.62

    @ViewBuilder
    private func face(kit: AtumKit) -> some View {
        switch Self.treatment(kind: kind, hasArt: art != nil, mark: mark, name: name) {
        case .image:
            ZStack {
                // A cut-out disc leaves its corners transparent; its own
                // colour behind it keeps an app tile a squircle.
                if let backplate = art?.backplate { backplate }
                art?.image
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
            }
        case .brand:
            if let design = atum?.design {
                AtumBrandTile(design: design, side: size, cut: brandInset ? .avatarInset : .avatar)
                    .accessibilityIdentifier("avatar.brand")
            }
        case let .mark(mark):
            ZStack {
                kit.color(.fillQuiet, scheme: scheme)
                AssistantMarkGlyphShape(shape: mark.shape)
                    .fill(AssistantMarkPalette.color(mark.color, scheme: scheme))
                    .frame(width: size * Self.markScale, height: size * Self.markScale)
            }
            .accessibilityIdentifier("avatar.mark")
        case let .monogram(value):
            ZStack {
                kit.monogram(scheme: scheme)
                Text(verbatim: value)
                    .font(.system(size: size * Self.monogramScale, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .foregroundStyle(.white)
                    .accessibilityIdentifier("avatar.monogram")
            }
        }
    }

    /// The initial over the side (FlowPhone: 19 px in a 52 px face, 13 in 34).
    /// The face itself already follows Dynamic Type through `size`.
    static let monogramScale: CGFloat = 0.37
}

extension EnvironmentValues {
    /// Draw Atum's face with the logo inset (64% instead of 70%), as the
    /// desktop's chat-list rows pass `inset` (`roster-conversations.tsx`).
    /// Set only by Home's chat-list rows; every other face keeps 70%.
    @Entry var atumAvatarBrandInset: Bool = false
    /// Team Space (owner, 2026-12-01): every face inside it is the app squircle,
    /// as in Slack. Set at the Team Space roots; personal chats keep `.personal`.
    @Entry var atumAvatarSurface: AvatarSurface = .personal
}

/// A decoded avatar thumbnail and, when its artwork is a cut-out (a disc or
/// round logo on transparent corners), the colour that fills the squircle
/// behind it (`AvatarBackplatePolicy`). Every avatar surface loads through
/// `load`, so no view repeats ImageIO or decides a shape, and none decodes on
/// the main actor.
struct AtumAvatarArt {
    let image: Image
    let backplate: Color?

    init(image: Image, backplate: Color? = nil) {
        self.image = image
        self.backplate = backplate
    }

    init(_ decoded: DecodedAvatar) {
        image = Image(uiImage: UIImage(cgImage: decoded.cgImage))
        backplate = decoded.backplate.map {
            Color(.sRGB, red: Double($0.red) / 255, green: Double($0.green) / 255,
                  blue: Double($0.blue) / 255, opacity: 1)
        }
    }

    /// What a view calls: the decode and the pixel sampling run on the shared
    /// decoder's own executor, never the caller's, and a thumbnail already
    /// decoded for the same bytes and size comes from its cache.
    static func load(data: Data, pixelSide: Int) async -> AtumAvatarArt? {
        await AtumAvatarArtDecoder.shared.decoded(data: data, pixelSide: pixelSide)
            .map(AtumAvatarArt.init)
    }

    /// The synchronous worker behind `load`. It is cheap to call from a test or
    /// a background task; a view must go through `load`.
    static func decode(data: Data, pixelSide: Int) -> AtumAvatarArt? {
        DecodedAvatar.decode(data: data, pixelSide: pixelSide).map(AtumAvatarArt.init)
    }
}

/// A decoded thumbnail and its backplate decision, as plain immutable values
/// that can cross actors. `CGImage` is immutable once made.
struct DecodedAvatar: @unchecked Sendable {
    let cgImage: CGImage
    let backplate: AvatarPixel?

    static func decode(data: Data, pixelSide: Int) -> DecodedAvatar? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: pixelSide,
                kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else { return nil }
        return DecodedAvatar(cgImage: cgImage, backplate: AvatarArtSampler.backplate(of: cgImage))
    }
}

/// A least-recently-used cache with a hard entry limit.
struct AvatarArtLRU<Key: Hashable, Value> {
    let capacity: Int
    private var values = [Key: Value]()
    /// Oldest first.
    private var order = [Key]()

    init(capacity: Int) { self.capacity = max(1, capacity) }

    var count: Int { values.count }

    mutating func value(for key: Key) -> Value? {
        guard let value = values[key] else { return nil }
        if let index = order.lastIndex(of: key) { order.remove(at: index) }
        order.append(key)
        return value
    }

    mutating func insert(_ value: Value, for key: Key) {
        if values.updateValue(value, forKey: key) != nil, let index = order.lastIndex(of: key) {
            order.remove(at: index)
        }
        order.append(key)
        while order.count > capacity { values.removeValue(forKey: order.removeFirst()) }
    }

    func contains(_ key: Key) -> Bool { values[key] != nil }

    mutating func removeAll() {
        values.removeAll()
        order.removeAll()
    }

    /// The value without marking it used (a view's initializer, which runs
    /// on every parent update, reads with this).
    func peek(_ key: Key) -> Value? { values[key] }
}

/// Decodes avatar thumbnails and samples their pixels off the main actor, and
/// remembers the result by content hash, so a face that appears on several
/// surfaces (or scrolls back into view) is decoded once. The cache holds at
/// most `capacity` thumbnails (about 200 faces is a few tens of MB at 3x).
actor AtumAvatarArtDecoder {
    static let shared = AtumAvatarArtDecoder(capacity: 200)

    private struct Key: Hashable {
        let contentHash: String
        let pixelSide: Int
    }

    private var cache: AvatarArtLRU<Key, DecodedAvatar>
    private(set) var hits = 0
    private(set) var misses = 0

    init(capacity: Int) { cache = AvatarArtLRU(capacity: capacity) }

    var cachedCount: Int { cache.count }

    func decoded(data: Data, pixelSide: Int) -> DecodedAvatar? {
        let key = Key(contentHash: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
                      pixelSide: pixelSide)
        if let hit = cache.value(for: key) {
            hits += 1
            return hit
        }
        misses += 1
        guard let decoded = DecodedAvatar.decode(data: data, pixelSide: pixelSide) else { return nil }
        cache.insert(decoded, for: key)
        return decoded
    }
}

/// The one candidate traversal used by Store, Home and chat. Matrix media is
/// attempted first when a room has it, then every public catalog candidate is
/// tried in declared order. Fetch, integrity or native-decode failure advances
/// to the next candidate; cancellation stops the traversal immediately.
/// Main-actor isolated like every caller (views' `.task`), so the Matrix thumbnail loader they pass
/// is never sent across isolation (Swift 6 region isolation) and the negative cache has one owner.
@MainActor
enum AtumAvatarCandidateLoader {
    static func candidates(avatar: LiveProductAvatar?, sha256: String?,
                           declared: [LiveProductRemoteArt]) -> [LiveProductRemoteArt] {
        if !declared.isEmpty { return declared }
        guard case let .photo(url, _) = avatar else { return [] }
        return [LiveProductRemoteArt(url: url, sha256: sha256)]
    }

    /// Decoded art and the source it came from, so the memo can share it
    /// with every other face that lists the same source.
    struct Loaded {
        let art: AtumAvatarArt
        let origin: AtumAvatarArtOrigin
    }

    static func load(matrixURI: String?, pixelSide: Int,
                     loadMatrixThumbnail: ((String, Int) async -> Data?)?,
                     remoteCandidates: [LiveProductRemoteArt], prefersRemote: Bool = false) async -> AtumAvatarArt? {
        await loadTracked(matrixURI: matrixURI, pixelSide: pixelSide,
                          loadMatrixThumbnail: loadMatrixThumbnail,
                          remoteCandidates: remoteCandidates, prefersRemote: prefersRemote)?.art
    }

    static func load(source: AtumAvatarSource, pixelSide: Int,
                     loadMatrixThumbnail: ((String, Int) async -> Data?)?) async -> Loaded? {
        await loadTracked(matrixURI: source.matrixURI, pixelSide: pixelSide,
                          loadMatrixThumbnail: loadMatrixThumbnail,
                          remoteCandidates: source.candidates, prefersRemote: source.prefersRemote)
    }

    private static func loadTracked(matrixURI: String?, pixelSide: Int,
                                    loadMatrixThumbnail: ((String, Int) async -> Data?)?,
                                    remoteCandidates: [LiveProductRemoteArt],
                                    prefersRemote: Bool) async -> Loaded? {
        guard !Task.isCancelled else { return nil }
        if prefersRemote, let loaded = await loadTracked(remoteCandidates: remoteCandidates, pixelSide: pixelSide) {
            return Task.isCancelled ? nil : loaded
        }
        guard !Task.isCancelled else { return nil }
        if let matrixURI, let loadMatrixThumbnail,
           let data = await loadMatrixThumbnail(matrixURI, pixelSide) {
            guard !Task.isCancelled else { return nil }
            if let art = await AtumAvatarArt.load(data: data, pixelSide: pixelSide) {
                return Task.isCancelled ? nil : Loaded(art: art, origin: .matrix(matrixURI))
            }
        }
        guard !Task.isCancelled else { return nil }
        if prefersRemote { return nil }
        return await loadTracked(remoteCandidates: remoteCandidates, pixelSide: pixelSide)
    }

    static func load(remoteCandidates: [LiveProductRemoteArt],
                     pixelSide: Int) async -> AtumAvatarArt? {
        await loadTracked(remoteCandidates: remoteCandidates, pixelSide: pixelSide)?.art
    }

    private static func loadTracked(remoteCandidates: [LiveProductRemoteArt],
                                    pixelSide: Int) async -> Loaded? {
        await loadTracked(
            remoteCandidates: remoteCandidates,
            pixelSide: pixelSide,
            fetch: { candidate in
                await AtumRemoteAvatarLoader.shared.data(for: candidate.url,
                                                          expectedSHA256: candidate.sha256)
            },
            rememberDecodeFailure: { candidate in
                await AtumRemoteAvatarLoader.shared.rememberDecodeFailure(for: candidate)
            }
        )
    }

    static func load(remoteCandidates: [LiveProductRemoteArt], pixelSide: Int,
                     fetch: (LiveProductRemoteArt) async -> Data?,
                     rememberDecodeFailure: ((LiveProductRemoteArt) async -> Void)? = nil)
        async -> AtumAvatarArt? {
        await loadTracked(remoteCandidates: remoteCandidates, pixelSide: pixelSide, fetch: fetch,
                          rememberDecodeFailure: rememberDecodeFailure)?.art
    }

    static func loadTracked(remoteCandidates: [LiveProductRemoteArt], pixelSide: Int,
                     fetch: (LiveProductRemoteArt) async -> Data?,
                     rememberDecodeFailure: ((LiveProductRemoteArt) async -> Void)? = nil)
        async -> Loaded? {
        for candidate in remoteCandidates {
            guard !Task.isCancelled else { return nil }
            let url = candidate.url
            guard url.scheme?.lowercased() == "https", url.host != nil,
                  url.user == nil, url.password == nil, url.fragment == nil,
                  let data = await fetch(candidate) else { continue }
            guard !Task.isCancelled else { return nil }
            guard let loaded = await AtumAvatarArt.load(data: data, pixelSide: pixelSide) else {
                if let rememberDecodeFailure { await rememberDecodeFailure(candidate) }
                continue
            }
            return Task.isCancelled ? nil : Loaded(art: loaded, origin: .remote(candidate))
        }
        return nil
    }
}

/// Where a face's decoded art came from: the room's Matrix media or one
/// public catalog candidate. The memo is keyed by it, so the Home row, the
/// chat title and the transcript share one decoded photo whatever order each
/// tries its sources in.
enum AtumAvatarArtOrigin: Hashable {
    case matrix(String)
    case remote(LiveProductRemoteArt)
}

/// Everything a face may load its photo from, in one value: the task key of
/// `AtumSourcedAvatar` and the memo's lookup.
struct AtumAvatarSource: Hashable {
    let matrixURI: String?
    let candidates: [LiveProductRemoteArt]
    let prefersRemote: Bool

    @MainActor init(matrixURI: String?, avatar: LiveProductAvatar?, sha256: String?,
                    declared: [LiveProductRemoteArt], prefersRemote: Bool = false) {
        self.matrixURI = matrixURI
        candidates = AtumAvatarCandidateLoader.candidates(avatar: avatar, sha256: sha256, declared: declared)
        self.prefersRemote = prefersRemote
    }

    /// The origins in the order `AtumAvatarCandidateLoader` tries them.
    /// Matrix media counts only when the caller can load it.
    func origins(matrixLoads: Bool) -> [AtumAvatarArtOrigin] {
        let matrix = matrixLoads ? matrixURI.map { [AtumAvatarArtOrigin.matrix($0)] } ?? [] : []
        let remote = candidates.map(AtumAvatarArtOrigin.remote)
        return prefersRemote ? remote + matrix : matrix + remote
    }
}

/// Decoded faces by origin, read synchronously, so a face that another
/// surface already showed is drawn on its first frame instead of after an
/// async load (owner report 25 Nov 2026: opening a chat blinked the agent's
/// photo out and back). It holds what `AtumAvatarArtDecoder` decoded; it
/// never fetches. One entry per origin keeps the sharpest copy.
///
/// The memo is one account's data: Matrix photos are read with that
/// account's session (personal and Team Space faces), and a Matrix URI is
/// not a secret, so another account asking for the same URI must never be
/// served the first account's bitmap. `LiveAppModel` begins a scope when an
/// account's product starts and ends it on every sign-out path; either
/// empties the memo. A load captures `scope` when it starts and `store`
/// drops its result once that scope has ended, so a decode that finishes
/// after sign-out cannot repopulate it.
@MainActor
final class AtumAvatarArtMemo {
    static let shared = AtumAvatarArtMemo(capacity: 200)

    struct Entry {
        let art: AtumAvatarArt
        let pixelSide: Int
    }

    struct Hit {
        let art: AtumAvatarArt
        /// The face's first-choice source at its own resolution or better:
        /// nothing a load could return would be better.
        let isFinal: Bool
    }

    /// The account the entries belong to; a new value for every begin or end.
    struct Scope: Equatable {
        let generation: UInt64
        let accountID: String?
    }

    private var cache: AvatarArtLRU<AtumAvatarArtOrigin, Entry>
    private(set) var scope = Scope(generation: 0, accountID: nil)

    init(capacity: Int) { cache = AvatarArtLRU(capacity: capacity) }

    var count: Int { cache.count }

    /// An account's product started. Another account's faces are dropped.
    func beginAccountScope(_ accountID: String) {
        guard scope.accountID != accountID else { return }
        reset(accountID: accountID)
    }

    /// The account signed out (or its session ended): drop every face.
    func endAccountScope() { reset(accountID: nil) }

    private func reset(accountID: String?) {
        cache.removeAll()
        scope = Scope(generation: scope.generation &+ 1, accountID: accountID)
    }

    /// The best art already decoded for `source`: its first origin that has
    /// any. `touch: false` reads without reordering the LRU.
    func hit(for source: AtumAvatarSource, pixelSide: Int, matrixLoads: Bool, touch: Bool = true) -> Hit? {
        for (index, origin) in source.origins(matrixLoads: matrixLoads).enumerated() {
            guard let entry = touch ? cache.value(for: origin) : cache.peek(origin) else { continue }
            return Hit(art: entry.art, isFinal: index == 0 && entry.pixelSide >= pixelSide)
        }
        return nil
    }

    /// Remembers a decode made under `loadScope` (the `scope` read when the
    /// load began); a load from an ended scope is dropped. Returns whether
    /// the art may still be shown.
    @discardableResult
    func store(_ art: AtumAvatarArt, origin: AtumAvatarArtOrigin, pixelSide: Int, scope loadScope: Scope) -> Bool {
        guard loadScope == scope else { return false }
        if let existing = cache.peek(origin), existing.pixelSide > pixelSide {
            _ = cache.value(for: origin)
            return true
        }
        cache.insert(Entry(art: art, pixelSide: pixelSide), for: origin)
        return true
    }

    func store(_ art: AtumAvatarArt, origin: AtumAvatarArtOrigin, pixelSide: Int) {
        store(art, origin: origin, pixelSide: pixelSide, scope: scope)
    }

    enum LoadOutcome {
        /// The face's sources decoded this (now remembered).
        case loaded(AtumAvatarArt)
        /// Nothing decoded: the photo is gone or unreadable.
        case failed
        /// The request was replaced; the newer one decides what shows.
        case cancelled
        /// The account the load began under has signed out meanwhile.
        case scopeEnded
    }

    /// Loads `source` and remembers what decoded, fenced to the scope that
    /// was current when the load began.
    func load(source: AtumAvatarSource, pixelSide: Int,
              loadMatrixThumbnail: ((String, Int) async -> Data?)?) async -> LoadOutcome {
        let loadScope = scope
        let loaded = await AtumAvatarCandidateLoader.load(source: source, pixelSide: pixelSide,
                                                           loadMatrixThumbnail: loadMatrixThumbnail)
        if Task.isCancelled { return .cancelled }
        guard loadScope == scope else { return .scopeEnded }
        guard let loaded else { return .failed }
        store(loaded.art, origin: loaded.origin, pixelSide: pixelSide, scope: loadScope)
        return .loaded(loaded.art)
    }
}

/// What a face shows while its source changes. A same-person change (a room
/// face replaced by the room info's, a member profile arriving, a new photo
/// URI) keeps the old picture until the new one is decoded; only a different
/// person, or a face that no longer has any source, clears it at once.
enum AtumAvatarArtTransition {
    static func start(hit: AtumAvatarArt?, current: AtumAvatarArt?,
                      sameIdentity: Bool, hasSource: Bool) -> AtumAvatarArt? {
        guard hasSource else { return nil }
        return hit ?? (sameIdentity ? current : nil)
    }

    /// The load's result, else the memo's smaller or second-choice copy;
    /// nothing when no source decoded (the photo is gone or unreadable).
    static func finish(loaded: AtumAvatarArt?, hit: AtumAvatarArt?) -> AtumAvatarArt? {
        loaded ?? hit
    }

    /// The frame's art before the task has run: the stored photo only for
    /// the same person with a source; a different person or a removed photo
    /// never draws it, not even for one frame.
    static func render(stored: AtumAvatarArt?, sameIdentity: Bool, hasSource: Bool,
                       hit: () -> AtumAvatarArt?) -> AtumAvatarArt? {
        guard hasSource else { return nil }
        return sameIdentity ? stored ?? hit() : hit()
    }
}

/// The one loading face, used by Home rows, the chat title and info sheet
/// header, the greeting and the transcript's faces: `AtumAvatar` plus the
/// load, seeded from `AtumAvatarArtMemo` on its first frame.
struct AtumSourcedAvatar: View {
    let kind: AtumAvatarKind
    let name: String
    let mark: AgentMark?
    let placeholder: AtumAvatar.Placeholder
    let size: CGFloat
    let source: AtumAvatarSource
    /// Who the face is (a room or Matrix user ID, else a name): a change of
    /// person drops the old photo on that same frame.
    let identity: String
    let pixelSide: Int
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?

    @State private var art: AtumAvatarArt?
    /// Whose photo `art` is. The body checks it before drawing `art`, so a
    /// reused view never shows the previous person for a frame while its
    /// task has not run yet.
    @State private var shownIdentity: String

    init(kind: AtumAvatarKind, name: String, mark: AgentMark? = nil,
         placeholder: AtumAvatar.Placeholder = .monogram, size: CGFloat,
         source: AtumAvatarSource, identity: String, pixelSide: Int? = nil,
         loadMatrixThumbnail: ((String, Int) async -> Data?)?) {
        self.kind = kind
        self.name = name
        self.mark = mark
        self.placeholder = placeholder
        self.size = size
        self.source = source
        self.identity = identity
        let pixelSide = pixelSide ?? AtumAvatar.thumbnailPixelSide(for: size)
        self.pixelSide = pixelSide
        self.loadMatrixThumbnail = loadMatrixThumbnail
        // The first frame already wears a photo another surface decoded.
        _art = State(initialValue: AtumAvatarArtMemo.shared.hit(
            for: source, pixelSide: pixelSide, matrixLoads: loadMatrixThumbnail != nil, touch: false)?.art)
        _shownIdentity = State(initialValue: identity)
    }

    var body: some View {
        AtumAvatar(kind: kind, name: name, art: displayedArt, mark: mark, placeholder: placeholder, size: size)
            .task(id: Load(source: source, pixelSide: pixelSide, identity: identity)) {
                let memo = AtumAvatarArtMemo.shared
                let matrixLoads = loadMatrixThumbnail != nil
                let hasSource = !source.origins(matrixLoads: matrixLoads).isEmpty
                let hit = memo.hit(for: source, pixelSide: pixelSide, matrixLoads: matrixLoads)
                art = AtumAvatarArtTransition.start(hit: hit?.art, current: art,
                                                    sameIdentity: shownIdentity == identity,
                                                    hasSource: hasSource)
                shownIdentity = identity
                guard hasSource, hit?.isFinal != true else { return }
                // A smaller or second-choice copy is on screen; the face's
                // own size and first choice still load and replace it.
                switch await memo.load(source: source, pixelSide: pixelSide,
                                       loadMatrixThumbnail: loadMatrixThumbnail) {
                case let .loaded(loaded):
                    art = loaded
                case .failed:
                    art = AtumAvatarArtTransition.finish(loaded: nil, hit: hit?.art)
                case .cancelled:
                    // The newer request for this face decides what shows.
                    return
                case .scopeEnded:
                    // Nothing the signed-out account decoded stays on a face.
                    art = nil
                }
            }
    }

    /// What this frame draws, decided synchronously: the stored photo only
    /// while it is still this person's and the face still has a source;
    /// otherwise whatever the memo already holds for the new face, else the
    /// placeholder. The task then settles `art` to the same answer.
    private var displayedArt: AtumAvatarArt? {
        AtumAvatarArtTransition.render(
            stored: art, sameIdentity: shownIdentity == identity,
            hasSource: !source.origins(matrixLoads: loadMatrixThumbnail != nil).isEmpty,
            hit: { AtumAvatarArtMemo.shared.hit(for: source, pixelSide: pixelSide,
                                                matrixLoads: loadMatrixThumbnail != nil, touch: false)?.art })
    }

    /// Identity is part of the key so a new person with the same source
    /// (two members without photos, a reused row) settles `shownIdentity`.
    /// Identities are IDs, not names, so a name-only update never reloads.
    private struct Load: Hashable {
        let source: AtumAvatarSource
        let pixelSide: Int
        let identity: String
    }
}

/// Public avatar bytes use an ephemeral, credential-free session, a bounded
/// memory/disk cache and an integrity key. A short negative cache prevents a
/// row recreated by scrolling from immediately repeating a known-bad fetch.
actor AtumRemoteAvatarLoader {
    static let shared = AtumRemoteAvatarLoader()

    private let cache: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.countLimit = 128
        cache.totalCostLimit = 16 * 1_024 * 1_024
        return cache
    }()
    private let maximumBytes = 5 * 1_024 * 1_024
    private let negativeCacheSeconds: TimeInterval = 20
    private var retryAfter = [String: TimeInterval]()
    /// Public catalog art survives a cold launch here. The key carries the
    /// URL and declared digest, so a changed photo is a new entry.
    private let diskCache = AvatarDiskCache()
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        return URLSession(configuration: configuration)
    }()

    func data(for url: URL, expectedSHA256: String?) async -> Data? {
        guard !Task.isCancelled else { return nil }
        let key = url.absoluteString + "#" + (expectedSHA256 ?? "")
        let objectKey = key as NSString
        let now = ProcessInfo.processInfo.systemUptime
        if let deadline = retryAfter[key], deadline > now { return nil }
        retryAfter.removeValue(forKey: key)
        if let cached = cache.object(forKey: objectKey) { return cached as Data }

        if let data = await diskCache.data(for: key),
           data.count <= maximumBytes, Self.matches(data, expectedSHA256: expectedSHA256) {
            cache.setObject(data as NSData, forKey: objectKey, cost: data.count)
            return data
        }
        guard !Task.isCancelled else { return nil }
        do {
            let (data, response) = try await session.data(from: url)
            guard !Task.isCancelled else { return nil }
            guard data.count <= maximumBytes,
                  let response = response as? HTTPURLResponse,
                  (200..<300).contains(response.statusCode),
                  response.mimeType?.hasPrefix("image/") == true,
                  Self.matches(data, expectedSHA256: expectedSHA256) else {
                rememberFailure(key, now: ProcessInfo.processInfo.systemUptime)
                return nil
            }
            cache.setObject(data as NSData, forKey: objectKey, cost: data.count)
            retryAfter.removeValue(forKey: key)
            _ = await diskCache.store(data, for: key)
            return data
        } catch {
            guard !Task.isCancelled else { return nil }
            rememberFailure(key, now: ProcessInfo.processInfo.systemUptime)
            return nil
        }
    }

    func rememberDecodeFailure(for candidate: LiveProductRemoteArt) {
        let key = candidate.url.absoluteString + "#" + (candidate.sha256 ?? "")
        cache.removeObject(forKey: key as NSString)
        rememberFailure(key, now: ProcessInfo.processInfo.systemUptime)
    }

    private func rememberFailure(_ key: String, now: TimeInterval) {
        retryAfter[key] = now + negativeCacheSeconds
        if retryAfter.count > 256 {
            retryAfter = retryAfter.filter { $0.value > now }
        }
    }

    private static func matches(_ data: Data, expectedSHA256: String?) -> Bool {
        guard let expectedSHA256 else { return true }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return digest.caseInsensitiveCompare(expectedSHA256) == .orderedSame
    }
}

/// Reads the pixels `AvatarBackplatePolicy` decides from.
enum AvatarArtSampler {
    /// Thumbnails further from square than this are cropped by the fill, so
    /// their corners are not the squircle's corners; they are left alone.
    private static let squareTolerance = 0.05

    static func backplate(of image: CGImage) -> AvatarPixel? {
        guard let samples = samples(of: image) else { return nil }
        return AvatarBackplatePolicy.backplate(corners: samples.corners, edges: samples.edges,
                                               interior: samples.interior)
    }

    static func samples(of image: CGImage)
        -> (corners: [AvatarPixel], edges: [AvatarPixel], interior: [AvatarPixel])? {
        let width = image.width
        let height = image.height
        guard width >= 8, height >= 8,
              abs(Double(width) / Double(height) - 1) <= squareTolerance,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let base = context.data else { return nil }
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        let inset = width >= 64 ? 2 : 1

        func pixel(_ x: Int, _ y: Int) -> AvatarPixel {
            let offset = (y * width + x) * 4
            let alpha = bytes[offset + 3]
            // The context stores premultiplied colour; the policy wants straight.
            func straight(_ value: UInt8) -> UInt8 {
                guard alpha > 0 else { return 0 }
                return UInt8(min(255, Int(value) * 255 / Int(alpha)))
            }
            return AvatarPixel(red: straight(bytes[offset]), green: straight(bytes[offset + 1]),
                               blue: straight(bytes[offset + 2]), alpha: alpha)
        }

        let right = width - 1 - inset
        let bottom = height - 1 - inset
        let near = width / 4
        let far = width - 1 - near
        let nearY = height / 4
        let farY = height - 1 - nearY
        return (corners: [pixel(inset, inset), pixel(right, inset), pixel(inset, bottom), pixel(right, bottom)],
                edges: [pixel(width / 2, inset), pixel(width / 2, bottom),
                        pixel(inset, height / 2), pixel(right, height / 2)],
                interior: [pixel(width / 2, height / 2),
                           pixel(near, nearY), pixel(far, nearY), pixel(near, farY), pixel(far, farY)])
    }
}

enum AssistantMarkPalette {
    static func color(_ value: AgentMarkColor, scheme: ColorScheme) -> Color {
        switch value {
        case .snow: return scheme == .dark ? Color(white: 0.92) : .white
        case .earth: return Color(red: 0.58, green: 0.38, blue: 0.22)
        case .coral: return Color(red: 1.00, green: 0.18, blue: 0.27)
        case .orange: return Color(red: 1.00, green: 0.39, blue: 0.00)
        case .amber: return Color(red: 1.00, green: 0.63, blue: 0.00)
        case .mint: return Color(red: 0.00, green: 0.78, blue: 0.48)
        case .teal: return Color(red: 0.00, green: 0.72, blue: 0.66)
        case .blue: return Color(red: 0.08, green: 0.49, blue: 0.96)
        case .violet: return Color(red: 0.52, green: 0.30, blue: 0.94)
        case .pink: return Color(red: 1.00, green: 0.16, blue: 0.55)
        case .stone: return Color(white: scheme == .dark ? 0.62 : 0.48)
        }
    }
    static func selection(_ scheme: ColorScheme) -> Color { scheme == .dark ? .white : .black }
}

struct AssistantMarkGlyphShape: Shape {
    let shape: AgentMarkShape

    func path(in rect: CGRect) -> Path {
        let inset = rect.insetBy(dx: rect.width * 0.08, dy: rect.height * 0.08)
        switch shape {
        case .circle: return Path(ellipseIn: inset)
        case .roundedSquare: return Path(roundedRect: inset, cornerRadius: rect.width * 0.24)
        case .diamond: return polygon(in: inset, sides: 4, rotation: -.pi / 2)
        case .spark: return radial(in: inset, points: 4, inner: 0.24, rotation: -.pi / 2)
        case .clover:
            var path = Path()
            let size = rect.width * 0.49
            for center in [CGPoint(x: rect.midX, y: rect.minY + size / 2),
                           CGPoint(x: rect.midX, y: rect.maxY - size / 2),
                           CGPoint(x: rect.minX + size / 2, y: rect.midY),
                           CGPoint(x: rect.maxX - size / 2, y: rect.midY)] {
                path.addEllipse(in: CGRect(x: center.x - size / 2, y: center.y - size / 2,
                                           width: size, height: size))
            }
            return path
        case .heart:
            var path = Path()
            path.move(to: CGPoint(x: rect.midX, y: rect.maxY * 0.92))
            path.addCurve(to: CGPoint(x: rect.minX + rect.width * 0.08, y: rect.midY * 0.82),
                          control1: CGPoint(x: rect.midX * 0.88, y: rect.maxY * 0.72),
                          control2: CGPoint(x: rect.minX, y: rect.midY * 1.25))
            path.addCurve(to: CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.30),
                          control1: CGPoint(x: rect.minX + rect.width * 0.06, y: rect.minY),
                          control2: CGPoint(x: rect.midX * 0.82, y: rect.minY))
            path.addCurve(to: CGPoint(x: rect.maxX - rect.width * 0.08, y: rect.midY * 0.82),
                          control1: CGPoint(x: rect.midX * 1.18, y: rect.minY),
                          control2: CGPoint(x: rect.maxX - rect.width * 0.06, y: rect.minY))
            path.addCurve(to: CGPoint(x: rect.midX, y: rect.maxY * 0.92),
                          control1: CGPoint(x: rect.maxX, y: rect.midY * 1.25),
                          control2: CGPoint(x: rect.midX * 1.12, y: rect.maxY * 0.72))
            return path
        case .flower: return radial(in: inset, points: 8, inner: 0.62, rotation: -.pi / 2)
        case .drop:
            var path = Path()
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addCurve(to: CGPoint(x: rect.midX, y: rect.maxY),
                          control1: CGPoint(x: rect.maxX * 1.04, y: rect.midY * 0.90),
                          control2: CGPoint(x: rect.maxX * 0.88, y: rect.maxY))
            path.addCurve(to: CGPoint(x: rect.midX, y: rect.minY),
                          control1: CGPoint(x: rect.minX * 1.12, y: rect.maxY),
                          control2: CGPoint(x: rect.minX * 0.96, y: rect.midY * 0.90))
            return path
        case .pebble: return Path(roundedRect: inset, cornerRadius: rect.width * 0.42)
        case .triangle: return polygon(in: inset, sides: 3, rotation: -.pi / 2)
        case .pentagon: return polygon(in: inset, sides: 5, rotation: -.pi / 2)
        case .star: return radial(in: inset, points: 5, inner: 0.45, rotation: -.pi / 2)
        case .hexagon: return polygon(in: inset, sides: 6, rotation: -.pi / 2)
        }
    }

    private func polygon(in rect: CGRect, sides: Int, rotation: CGFloat) -> Path {
        radial(in: rect, points: sides, inner: 1, rotation: rotation)
    }

    private func radial(in rect: CGRect, points: Int, inner: CGFloat, rotation: CGFloat) -> Path {
        var path = Path()
        let count = inner == 1 ? points : points * 2
        let radius = min(rect.width, rect.height) / 2
        for index in 0..<count {
            let angle = rotation + CGFloat(index) / CGFloat(count) * .pi * 2
            let length = inner == 1 || index.isMultiple(of: 2) ? radius : radius * inner
            let point = CGPoint(x: rect.midX + cos(angle) * length,
                                y: rect.midY + sin(angle) * length)
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }
}

/// Shared overlapping circular avatar cluster with optional "+n" overflow mark.
struct AtumAvatarStack<Item: Identifiable, Avatar: View>: View {
    let items: [Item]
    let overlap: CGFloat
    let maxVisible: Int?
    let overflowCount: Int
    let overflowLeadingPadding: CGFloat
    let avatar: (Item) -> Avatar

    init(items: [Item], overlap: CGFloat, maxVisible: Int? = nil,
         overflowCount: Int? = nil, overflowLeadingPadding: CGFloat = 4,
         @ViewBuilder avatar: @escaping (Item) -> Avatar) {
        self.items = items
        self.overlap = overlap
        self.maxVisible = maxVisible
        let shownCount = maxVisible.map { min(items.count, $0) } ?? items.count
        self.overflowCount = overflowCount ?? max(items.count - shownCount, 0)
        self.overflowLeadingPadding = overflowLeadingPadding
        self.avatar = avatar
    }

    var body: some View {
        let visible = maxVisible.map { Array(items.prefix($0)) } ?? items
        HStack(spacing: visible.count > 1 ? -overlap : 0) {
            ForEach(visible) { item in
                avatar(item)
            }
            if overflowCount > 0 {
                Text(verbatim: "+\(overflowCount)")
                    .monospacedDigit()
                    .padding(.leading, overflowLeadingPadding)
            }
        }
    }
}
