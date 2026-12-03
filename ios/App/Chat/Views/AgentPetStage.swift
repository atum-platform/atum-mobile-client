import AtumChat
import AtumDesign
import AtumNativeAPI
import CryptoKit
import ImageIO
import SwiftUI
import UIKit

/// The assistant's companion reader for a chat (W4-AK1
/// `LiveAppModel.assistantPet(roomID:)`): one observable reader per agent,
/// shared with the card's Pet row. Nil for a room that is not my assistant's.
struct AssistantCompanions: Sendable {
    var reader: @MainActor @Sendable (String) -> AgentPetReader?
    /// R17: the Store's Pets shelf, where the phone changes a companion
    /// (desktop's in-chat picker; the card's Pet row opens the same shelf).
    var openStore: (@MainActor @Sendable (StoreSectionKind) -> Void)?

    init(reader: @escaping @MainActor @Sendable (String) -> AgentPetReader?,
         openStore: (@MainActor @Sendable (StoreSectionKind) -> Void)? = nil) {
        self.reader = reader
        self.openStore = openStore
    }

    static let none = AssistantCompanions(reader: { _ in nil })

    func opening(_ store: @escaping @MainActor @Sendable (StoreSectionKind) -> Void) -> Self {
        AssistantCompanions(reader: reader, openStore: store)
    }
}

/// Desktop's pet copy (`src/matrix/pet-copy.ts`), pinned in the export.
enum AgentPetCopyKey: String, CaseIterable {
    case actions = "src.matrix.pet-copy.petCopy.actions"
    case wave = "src.matrix.pet-copy.petCopy.wave"
    case sit = "src.matrix.pet-copy.petCopy.sit"
    case lounge = "src.matrix.pet-copy.petCopy.lounge"
    case change = "src.matrix.pet-copy.petCopy.change"
    case hide = "src.matrix.pet-copy.petCopy.hide"
    case visible = "src.matrix.pet-copy.petCopy.visible"
    case conflict = "src.matrix.pet-copy.petCopy.conflict"
    case unavailable = "src.matrix.pet-copy.petCopy.unavailable"

    static func failure(_ value: AgentPetWriteFailure) -> Self {
        switch value {
        case .conflict: .conflict
        case .unavailable: .unavailable
        }
    }
}

extension EnvironmentValues {
    @Entry var assistantCompanions: AssistantCompanions = .none
}

extension LiveAppModel {
    var assistantCompanionReads: AssistantCompanions {
        AssistantCompanions(reader: { [weak self] in self?.assistantPet(roomID: $0) })
    }
}

extension View {
    func observeAgentPet(_ reader: AgentPetReader?) -> some View {
        modifier(AgentPetObservation(reader: reader))
    }
}

private struct AgentPetObservation: ViewModifier {
    let reader: AgentPetReader?
    @State private var isVisible = false
    @State private var observing: AgentPetReader?

    func body(content: Content) -> some View {
        content
            .onAppear {
                isVisible = true
                observe(reader)
            }
            .onChange(of: reader.map(ObjectIdentifier.init)) { _, _ in
                if isVisible { observe(reader) }
            }
            .onDisappear {
                isVisible = false
                observe(nil)
            }
    }

    private func observe(_ next: AgentPetReader?) {
        guard observing !== next else { return }
        observing?.endObserving()
        observing = next
        next?.beginObserving()
    }
}

/// A companion's art from the pinned design export. A bundled pet draws its
/// desktop sprite sheet (wave 4s `pets/<slug>/spritesheet.webp` with
/// `pet-sprites.json`), digest- and size-checked before it is drawn. A pet
/// without a sheet falls back to its Store still (`store-art.json`), as PET1
/// drew it. The phone has no route for a personal pet's bytes, so those draw
/// nothing. The engine's numbers come from the same export (`pet-engine.json`).
@MainActor
enum AgentPetArt {
    struct Art {
        enum Kind {
            /// The Store still: it glides, and waves, hops and settles as cues.
            case still(Image, aspect: CGFloat)
            /// Desktop's sheet and its decoded pixels.
            case sheet(PetSprite, AgentPetSheet)
        }

        let kind: Kind

        var isSheet: Bool {
            if case .sheet = kind { true } else { false }
        }

        /// The desktop rows this art can draw. The engine resolves every pose
        /// against them through desktop's alias and stand-in chain.
        var stateRows: [String] {
            switch kind {
            case .still: ["idle", "running", "waving", "jumping", "lounging"]
            case let .sheet(sprite, _): sprite.stateRows
            }
        }

        var locomotion: PetStageTuning.Locomotion? {
            if case let .sheet(sprite, _) = kind { return sprite.locomotion }
            return .walk
        }

        var loopMs: Double {
            if case let .sheet(sprite, _) = kind { return sprite.loopMs }
            return 1_100
        }

        /// The cell she is drawn in, the room the lane keeps above the walk
        /// line, and how far her cell hangs below it (her feet are on the line,
        /// desktop `stage.tsx:130`).
        struct Layout: Equatable {
            var width: CGFloat
            var height: CGFloat
            var lane: CGFloat
            var belowFeet: CGFloat

            /// Her feet below the cell's top.
            var footY: CGFloat { height - belowFeet }
        }

        /// PET-SEAT: a sheet draws at the phone's whole-pixel size
        /// (`PetPhoneSize`), not desktop's window size.
        func layout(scale: Double, tuning: PetStageTuning, displayScale: CGFloat = 3) -> Layout {
            switch kind {
            case let .still(_, aspect):
                let height = AgentPetStage.height(scale: scale)
                return Layout(width: height * aspect, height: height, lane: height, belowFeet: 0)
            case let .sheet(sprite, _):
                let size = PetPhoneSize.cell(frameWidth: sprite.frameWidth, frameHeight: sprite.frameHeight,
                                             scale: scale, displayScale: Double(displayScale), tuning: tuning)
                let foot = sprite.footY(height: size.height)
                return Layout(width: CGFloat(size.width), height: CGFloat(size.height),
                              lane: CGFloat(sprite.standingHeight(height: size.height)),
                              belowFeet: CGFloat(size.height - foot))
            }
        }
    }

    /// Desktop's engine numbers, once per run. Without them nothing draws.
    static let tuning: PetStageTuning? = try? PetStageTuning.decode(AtumDesign.data(for: "pet-engine.json"))

    private static let sprites: PetSpriteCatalog? = try? PetSpriteCatalog.decode(AtumDesign.data(for: "pet-sprites.json"))

    /// Decoded once per slug.
    private static var cache = [String: Art?]()

    static func art(for asset: AgentPetProjection.AssetReference) -> Art? {
        guard case let .bundled(slug) = asset, tuning != nil else { return nil }
        if let cached = cache[slug] { return cached }
        let art = sheet(slug) ?? still(slug)
        cache[slug] = art
        return art
    }

    private static func verified(_ resource: String, sha256: String) -> Data? {
        guard let data = try? AtumDesign.data(for: resource) else { return nil }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return digest == sha256 ? data : nil
    }

    private static func sheet(_ slug: String) -> Art? {
        guard let sprite = sprites?.items["pet/\(slug)"],
              let data = verified(sprite.resource, sha256: sprite.sha256),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(
                  source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              image.width == sprite.sheetWidth, image.height == sprite.sheetHeight
        else { return nil }
        return Art(kind: .sheet(sprite, AgentPetSheet(image: image, sprite: sprite)))
    }

    private static func still(_ slug: String) -> Art? {
        guard let catalog = try? AtumStoreArtCatalog.load(), let item = catalog.items["pet/\(slug)"],
              let data = verified(item.resource, sha256: item.sha256),
              let source = UIImage(data: data), source.size.height > 0,
              let decoded = AtumAvatarArt.decode(data: data, pixelSide: AgentPetStage.decodePixelSide)
        else { return nil }
        return Art(kind: .still(decoded.image, aspect: source.size.width / source.size.height))
    }
}

/// A decoded sheet and the cells cut from it so far. A cell shares the
/// sheet's pixels; desktop draws the same way from one image
/// (`pet-sprite-canvas.tsx:299`).
@MainActor
final class AgentPetSheet {
    private let image: CGImage
    private let frameWidth: Int
    private let frameHeight: Int
    private var cells = [Int: CGImage]()

    init(image: CGImage, sprite: PetSprite) {
        self.image = image
        frameWidth = sprite.frameWidth
        frameHeight = sprite.frameHeight
    }

    func cell(row: Int, frame: Int) -> CGImage? {
        let key = row << 8 | frame
        if let cell = cells[key] { return cell }
        let rect = CGRect(x: frame * frameWidth, y: row * frameHeight, width: frameWidth, height: frameHeight)
        guard let cell = image.cropping(to: rect) else { return nil }
        cells[key] = cell
        return cell
    }
}

/// Desktop `AgentPet` and `MatrixPetStage` (`pet/agent-pet.tsx:112-133`,
/// `pet/stage.tsx`) on the phone. The assistant's companion walks and loafs
/// along a lane the width of the chat column, standing on the composer, by
/// desktop's engine (`PetStageEngine`). The lane is part of the composer's
/// bar, so the transcript keeps the newest message above her and she never
/// covers the composer's controls. Her feet stand on the composer's glass
/// (PET-SEAT): `floorDrop` is the measured drop from the composer's top to
/// its glass surface, so she stays on it whatever the composer draws above
/// the glass. Only her body takes touches: a tap opens her actions, and a
/// hold picks her up to carry her along the column (desktop's pick-up,
/// `PetCarry`); a hold released in place is desktop's click and opens the
/// same actions. Loading, none, off (Hidden) and unavailable draw nothing
/// and take no room; nothing draws before the first read resolves. Reduce
/// Motion holds her still (desktop `still`), as does anything covering the chat.
struct AgentPetStage: View {
    let roomID: String
    let design: LiveDesign
    /// Something covers the chat (a sheet, a page, the message menu).
    var away = false
    /// The assistant is answering (desktop `usePetWork`: `working`).
    var working = false
    /// Changes whenever the person does something in the chat; it keeps her awake.
    var activity = 0
    /// PET-SEAT: the composer's measured drop from its top to its glass.
    var floorDrop: CGFloat = 0

    /// Desktop sizes by `scale ** 0.4` around its nominal standing height
    /// (`pet-engine/profile.ts:86`); the phone's nominal height is smaller.
    static let nominalHeight: CGFloat = 44
    static let heightRange: ClosedRange<CGFloat> = 32...56
    static var decodePixelSide: Int { Int((heightRange.upperBound * 2 * 3).rounded(.up)) }

    static func height(scale: Double) -> CGFloat {
        let raw = nominalHeight * CGFloat(pow(max(scale, 0.1), 0.4))
        return min(heightRange.upperBound, max(heightRange.lowerBound, raw))
    }

    @Environment(\.assistantCompanions) private var companions

    var body: some View {
        let reader = companions.reader(roomID)
        let companion = reader?.shownCompanion
        let art = companion.flatMap { AgentPetArt.art(for: $0.asset) }
        let tuning = AgentPetArt.tuning
        VStack(spacing: 0) {
            if let reader, let companion, let art, let tuning {
                AgentPetLane(roomID: roomID, reader: reader, companion: companion, art: art, tuning: tuning,
                             design: design,
                             away: away, working: working, activity: activity, floorDrop: floorDrop,
                             openStore: companions.openStore)
                    .id(companion.id)
                    .chatMotionTransition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity)
        .chatMotion(.standard, value: companion?.id)
        .observeAgentPet(reader)
        .onChange(of: reader?.writeFailure) { _, failure in
            guard let failure else { return }
            AccessibilityNotification.Announcement(design.text(AgentPetCopyKey.failure(failure).rawValue)).post()
        }
    }
}

/// The host loop of desktop's stage (`stage.tsx:317-443`): one beat timer,
/// a linear glide for a walk, no work while she is still, asleep or away.
@MainActor @Observable
final class AgentPetStageDriver {
    struct Input: Equatable {
        var width: Double
        var petWidth: Double
        var rows: [String]
        var locomotion: PetStageTuning.Locomotion?
        var loopMs: Double
        var reducedMotion: Bool
        var actionsPresented: Bool
        var away: Bool
        var work: PetStageEngine.Work

        var still: Bool { reducedMotion || actionsPresented }
    }

    /// Her leading edge in the lane; nil until the first beat places her.
    private(set) var x: CGFloat?
    private(set) var pose = PetStageEngine.Pose.idle
    private(set) var mirror = false
    private(set) var visible = false
    /// A walk's direction along the line (+1 toward the trailing end), or 0 standing.
    private(set) var direction = 0
    /// Desktop holds the sheet on a still frame when nothing moves (`stage.tsx:272`).
    private(set) var paused = true

    @ObservationIgnored private var model: PetStageModel?
    @ObservationIgnored private var input: Input?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var lastActive = 0.0
    @ObservationIgnored private var commandID = 0
    /// She is being carried: no beat moves her.
    @ObservationIgnored private var held = false
    private let restKey: String
    private let tuning: PetStageTuning
    private let origin = ContinuousClock.now

    /// Where each assistant's companion last rested, for this run of the app
    /// (desktop keeps it per agent in window storage, `rest.ts:42`).
    private static var rests = [String: Double]()

    init(restKey: String, tuning: PetStageTuning) {
        self.restKey = restKey
        self.tuning = tuning
    }

    private var now: Double {
        let elapsed = (ContinuousClock.now - origin).components
        return Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
    }

    func update(_ next: Input) {
        guard next != input else { return }
        if model?.petWidth != next.petWidth || model?.stateRows != next.rows
            || model?.locomotion != next.locomotion || model?.loopMs != next.loopMs {
            remember()
            model = PetStageModel(petWidth: next.petWidth, stateRows: next.rows, tuning: tuning,
                                  locomotion: next.locomotion, loopMs: next.loopMs)
        }
        input = next
        beat()
    }

    /// The action dismisses the menu and submits the command in the same beat
    /// (desktop `actions.ts:85`). SwiftUI sends the updated input after the tap.
    func command(_ action: PetStageEngine.Action) {
        input?.actionsPresented = false
        commandID += 1
        lastActive = now
        beat(commands: .init(id: commandID, actions: [action]))
    }

    /// The person did something: it wakes her, never restarts her (`stage.tsx:453`).
    func active() {
        lastActive = now
        if model?.state?.wakeAt == nil, input?.work == .idle, input?.still == false, input?.away == false {
            beat()
        }
    }

    func stop() {
        remember()
        timer?.cancel()
        timer = nil
    }

    /// PET-SEAT: the person picked her up (desktop `pointerDown`): the
    /// engine waits while she is carried. Returns where she is now: during a
    /// walk `x` already holds the walk's end (it animates there).
    func pickUp() -> Double? {
        let now = self.now
        held = true
        lastActive = now
        timer?.cancel()
        timer = nil
        return model?.position(at: now) ?? x.map { Double($0) }
    }

    /// The person let go (desktop `pointerUp`): she stands at `x` on the
    /// floor and roams again a second later.
    func drop(at x: Double, facingRight: Bool) {
        held = false
        guard var model, let input else { return }
        let now = self.now
        lastActive = now
        guard let state = model.land(at: x, now: now, world: world(input), facingRight: facingRight) else { return }
        self.model = model
        draw(state, now: now)
        paused = true
        if state.visible { Self.rests[restKey] = PetStageModel.restFraction(state.x, world: world(input)) }
        schedule(at: state.wakeAt, now: now)
    }

    private func world(_ input: Input) -> PetStageEngine.World {
        PetStageModel.world(width: input.width, petWidth: input.petWidth, inset: ChatLayout.sideMargin)
    }

    private func remember() {
        guard let model, let input,
              let fraction = model.restingFraction(at: now, world: world(input)) else { return }
        Self.rests[restKey] = fraction
    }

    private func beat(commands: PetStageEngine.Commands? = nil) {
        timer?.cancel()
        timer = nil
        guard !held, var model, let input else { return }
        let now = self.now
        if input.work != .idle { lastActive = now }
        let idle = max(0, now - lastActive)
        let signals = PetStageEngine.Signals(work: input.work, idleMs: idle, away: input.away,
                                             reducedMotion: input.still)
        let state = model.beat(now: now, world: world(input), signals: signals, commands: commands,
                               restored: model.state == nil ? Self.rests[restKey] : nil,
                               rng: { Double.random(in: 0..<1) })
        self.model = model
        draw(state, now: now)
        paused = PetSprite.paused(state, signals: signals)
        if state.motion == nil, state.visible {
            Self.rests[restKey] = PetStageModel.restFraction(state.x, world: world(input))
        }
        let next: Double? = if let motion = state.motion {
            motion.startedAt + motion.durationMs
        } else if let wake = state.wakeAt {
            // Reaching the sleep threshold is itself a beat (`stage.tsx:440`).
            min(wake, now + max(1, tuning.sleepAfterMs - idle))
        } else {
            nil
        }
        schedule(at: next, now: now)
    }

    private func schedule(at next: Double?, now: Double) {
        guard let next else { return }
        let delay = Int(max(1, next - now).rounded(.up))
        timer = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delay))
            guard !Task.isCancelled else { return }
            self?.beat()
        }
    }

    private func draw(_ state: PetStageEngine.State, now: Double) {
        visible = state.visible
        pose = state.intent.pose
        mirror = state.intent.mirror
        direction = state.motion.map { $0.toX == $0.fromX ? 0 : ($0.toX > $0.fromX ? 1 : -1) } ?? 0
        let current = CGFloat(PetStageEngine.position(state, at: now).x)
        if x != current {
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) { x = current }
        }
        if let motion = state.motion, state.intent.targetX == motion.toX {
            let remaining = (motion.startedAt + motion.durationMs - now) / 1_000
            withAnimation(Motion.travel(duration: remaining)) { x = CGFloat(motion.toX) }
        }
    }
}

/// The lane: her width of the column, her standing height above the walk
/// line, and her body on it. A sheet's cell is taller than she stands (its
/// transparent margin and a jump draw above the lane). PET-SEAT: her feet
/// stand on the floor, the composer's glass, `floorDrop` below the lane's
/// bottom; the cell is placed from the lane's top by `PetSeat.cellTop`, never
/// by a flexible frame (whose height grows to the cell and sank her by
/// `cell − lane` in r17).
private struct AgentPetLane: View {
    let reader: AgentPetReader
    let companion: AgentPetProjection.Companion
    let art: AgentPetArt.Art
    let tuning: PetStageTuning
    let design: LiveDesign
    let away: Bool
    let working: Bool
    let activity: Int
    let floorDrop: CGFloat
    let openStore: (@MainActor @Sendable (StoreSectionKind) -> Void)?

    @Environment(\.chatReducesMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.displayScale) private var displayScale
    @State private var driver: AgentPetStageDriver
    @State private var actionsPresented = false
    /// PET-SEAT: she is in the person's hand.
    @State private var carry: PetCarry?
    @State private var pickups = 0

    init(roomID: String, reader: AgentPetReader, companion: AgentPetProjection.Companion, art: AgentPetArt.Art,
         tuning: PetStageTuning, design: LiveDesign, away: Bool, working: Bool, activity: Int,
         floorDrop: CGFloat, openStore: (@MainActor @Sendable (StoreSectionKind) -> Void)?) {
        self.reader = reader
        self.companion = companion
        self.art = art
        self.tuning = tuning
        self.design = design
        self.away = away
        self.working = working
        self.activity = activity
        self.floorDrop = floorDrop
        self.openStore = openStore
        _driver = State(initialValue: AgentPetStageDriver(restKey: roomID, tuning: tuning))
    }

    var body: some View {
        // The account's binding scale sizes her (`profile.ts:58`), at the phone's whole-pixel steps.
        let layout = art.layout(scale: companion.scale, tuning: tuning, displayScale: displayScale)
        GeometryReader { proxy in
            let input = AgentPetStageDriver.Input(
                width: proxy.size.width, petWidth: layout.width, rows: art.stateRows,
                locomotion: art.locomotion, loopMs: art.loopMs,
                // Desktop holds her still while her menu or picker is open (`stage.tsx:412`).
                reducedMotion: reduceMotion, actionsPresented: actionsPresented,
                away: away || scenePhase != .active,
                work: working ? .working : .idle)
            let resting = PetSeat.cellTop(laneHeight: Double(proxy.size.height), floorDrop: Double(floorDrop),
                                          footY: Double(layout.footY))
            let top = resting - (carry?.lift ?? 0)
            let span = PetStageModel.world(width: proxy.size.width, petWidth: layout.width,
                                           inset: ChatLayout.sideMargin).free.first
                ?? PetStageEngine.Span(left: 0, right: 0)
            let maxLift = PetCarry.maxLift(laneTop: Double(proxy.frame(in: .global).minY), restingCellTop: resting,
                                           ceiling: Self.ceiling)
            petFigure(width: layout.width, height: layout.height, span: span, maxLift: maxLift)
                // Leading, so right-to-left languages walk her from the other side.
                .padding(.leading, carry.map { CGFloat($0.x) } ?? driver.x ?? 0)
                // A fixed frame the lane's size, her cell hung from its top-leading corner.
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                .offset(y: pixelAligned(top))
                .opacity(driver.x != nil && driver.visible ? 1 : 0)
                .onAppear { driver.update(input) }
                .onChange(of: input) { _, next in driver.update(next) }
                .onChange(of: activity) { _, _ in driver.active() }
                .onChange(of: away) { _, covered in if covered { release(openingActions: false) } }
                .onChange(of: scenePhase) { _, phase in if phase != .active { release(openingActions: false) } }
                .onDisappear {
                    release(openingActions: false)
                    driver.stop()
                }
        }
        .frame(height: layout.lane)
    }

    /// Below the status bar and the chat's title bar: a carried pet never
    /// rises under them.
    private static var ceiling: Double {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        let safeTop = scene?.keyWindow?.safeAreaInsets.top ?? 59
        return Double(safeTop) + 52
    }

    private func pixelAligned(_ y: Double) -> CGFloat {
        let scale = max(1, displayScale)
        return (CGFloat(y) * scale).rounded() / scale
    }

    @ViewBuilder private func petBody(width: CGFloat, height: CGFloat) -> some View {
        let rightToLeft = layoutDirection == .rightToLeft
        // Carried, she takes desktop's `carried` row (`stage.tsx:510`) and faces the way she moves.
        let pose = carry == nil ? driver.pose : .carried
        let direction = carry == nil ? driver.direction : 0
        let mirror = carry?.facingRight ?? driver.mirror
        switch art.kind {
        case let .still(image, _):
            // Desktop's sprites face left; walking toward the trailing side mirrors her.
            AgentPetBody(image: image, width: width, height: height, pose: pose,
                         mirrored: mirror != rightToLeft)
                .contentShape(Rectangle())
        case let .sheet(sprite, sheet):
            // On screen, a right-to-left line runs the other way.
            let paint = sprite.paint(pose: pose, direction: rightToLeft ? -direction : direction,
                                     mirror: mirror != rightToLeft, tuning: tuning)
            let box = sprite.hitBox(pose: pose, mirrored: paint.mirrored)
            let k = height / CGFloat(sprite.frameHeight)
            AgentPetSheetBody(sheet: sheet, paint: paint, stepMs: sprite.stepMs(frames: paint.frames),
                              paused: carry == nil ? driver.paused : reduceMotion, width: width, height: height)
                // Only her painted body takes a touch (`hit-box.ts`).
                .contentShape(Rectangle().path(in: CGRect(x: box.x * k, y: box.y * k,
                                                          width: box.width * k, height: box.height * k)))
        }
    }

    /// Her body and its touches. A tap opens her actions. A hold (a still
    /// finger for `PetCarry.holdSeconds`) picks her up with a light tick,
    /// and the drag that follows carries her; released in place it is
    /// desktop's click and opens the same actions, released elsewhere she
    /// falls back onto the composer. A finger that moves before the hold is
    /// a swipe: neither gesture takes it (TOUCH1). VoiceOver's activate
    /// opens the actions.
    private func petFigure(width: CGFloat, height: CGFloat, span: PetStageEngine.Span, maxLift: Double) -> some View {
        petBody(width: width, height: height)
            .gesture(
                LongPressGesture(minimumDuration: PetCarry.holdSeconds, maximumDistance: PetCarry.holdSlop)
                    .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
                    .onChanged { value in
                        guard case let .second(true, drag) = value else { return }
                        if carry == nil {
                            let facingRight = driver.mirror
                            let x = driver.pickUp() ?? 0
                            carry = PetCarry(x: x, span: span, maxLift: maxLift, facingRight: facingRight)
                            pickups += 1
                        }
                        if let drag {
                            let dx = layoutDirection == .rightToLeft ? -drag.translation.width : drag.translation.width
                            carry?.move(dx: Double(dx), dy: Double(drag.translation.height))
                        }
                    }
                    .onEnded { _ in release(openingActions: true) }
            )
            // A tap beside the hold, not behind it: as the second half of an
            // exclusive gesture it waited on the hold failing and a plain tap
            // opened nothing (r19 hosted UI, AgentPlacePetUITests). A hold
            // released in place opens the same actions, so both firing is one
            // open; a carry moves the finger, which a tap does not survive.
            .simultaneousGesture(TapGesture().onEnded { if carry == nil { openActions() } })
            .sensoryFeedback(.impact(weight: .light), trigger: pickups)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(design.text(AssistantCardCopyKey.pet.rawValue))
            .accessibilityValue(companion.name)
            .accessibilityIdentifier("chat.pet")
            .accessibilityAction { openActions() }
            .popover(isPresented: $actionsPresented, arrowEdge: .bottom) {
                AgentPetActionsPanel(design: design) { actionButtons }
                    .presentationCompactAdaptation(.popover)
            }
    }

    private func openActions() {
        driver.active()
        actionsPresented = true
    }

    /// The carry ends: she lands on the floor (falling, unless Reduce Motion)
    /// and a release in place opens her actions. Nothing when she is not held.
    private func release(openingActions: Bool) {
        guard let held = carry else { return }
        switch held.drop {
        case let .click(x):
            driver.drop(at: x, facingRight: held.facingRight)
            carry = nil
            if openingActions { openActions() }
        case let .settle(x):
            driver.drop(at: x, facingRight: held.facingRight)
            withAnimation(reduceMotion ? nil : Motion.fall(duration: PetCarry.fallSeconds(lift: held.lift))) {
                carry = nil
            }
        }
    }

    /// Desktop's actions (`pet/actions.ts:112-174`), as far as the phone has
    /// them: Wave, Sit and Lounge; Change companion (the Store's Pets shelf);
    /// Hide. Chat (pet chat), Size, Pop out and Settings have no phone surface.
    @ViewBuilder private var actionButtons: some View {
        poseButton(.wave, .wave)
        poseButton(.sit, .sit)
        poseButton(.lounge, .lounge)
        Button(design.text(AgentPetCopyKey.change.rawValue)) {
            actionsPresented = false
            openStore?(.pets)
        }
        .disabled(openStore == nil)
        .accessibilityIdentifier("chat.pet.change")
        Button(design.text(AgentPetCopyKey.hide.rawValue)) {
            actionsPresented = false
            Task { await reader.setShown(false) }
        }
        .disabled(reader.visibility?.shown != true)
        .accessibilityIdentifier("chat.pet.hide")
    }

    private func poseButton(_ key: AgentPetCopyKey, _ action: PetStageEngine.Action) -> some View {
        Button(design.text(key.rawValue)) {
            actionsPresented = false
            driver.command(action)
        }
        .accessibilityIdentifier("chat.pet.\(key)")
    }
}

/// Desktop's paw popover section (`pet/popover.tsx:125`, `menu.tsx:39`):
/// "Actions" over the same buttons as the menu, two to a row.
private struct AgentPetActionsPanel<Buttons: View>: View {
    let design: LiveDesign
    @ViewBuilder let buttons: () -> Buttons
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let kit = design.kit
        VStack(alignment: .leading, spacing: kit.space(.s2)) {
            Text(design.text(AgentPetCopyKey.actions.rawValue))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(kit.color(.ink, scheme: scheme))
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                      alignment: .leading, spacing: kit.space(.s2)) {
                Group { buttons() }
                    .buttonStyle(.borderless)
                    .frame(minHeight: 44, alignment: .leading)
            }
        }
        .padding(kit.space(.s4))
        .frame(minWidth: 260)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.pet.actions")
    }
}

/// Her body from desktop's sheet (`pet-sprite-canvas.tsx:219-276`): the
/// row for the pose, stepping its real frames across the sheet's loop,
/// nearest-neighbour as the canvas draws (`imageSmoothingEnabled = false`).
/// A new row starts at its first frame; a paused cell holds its first frame.
private struct AgentPetSheetBody: View {
    let sheet: AgentPetSheet
    let paint: PetSprite.Paint
    let stepMs: Double
    let paused: Bool
    let width: CGFloat
    let height: CGFloat
    @State private var started = Date()

    var body: some View {
        Group {
            if paused {
                cell(0)
            } else {
                TimelineView(.periodic(from: started, by: stepMs / 1_000)) { context in
                    let steps = Int(max(0, context.date.timeIntervalSince(started)) * 1_000 / stepMs)
                    cell(steps % max(1, paint.frames))
                }
            }
        }
        .frame(width: width, height: height)
        .onChange(of: paint) { _, _ in started = .now }
        .onChange(of: paused) { _, _ in started = .now }
        .accessibilityHidden(true)
    }

    @ViewBuilder private func cell(_ frame: Int) -> some View {
        if let image = sheet.cell(row: paint.row, frame: frame) {
            Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(.none)
                .frame(width: width, height: height)
                .scaleEffect(x: paint.mirrored ? -1 : 1, y: 1)
        } else {
            Color.clear
        }
    }
}

/// Her body. A still glides; the wave, hop and settle are its only poses.
private struct AgentPetBody: View {
    let image: Image
    let width: CGFloat
    let height: CGFloat
    let pose: PetStageEngine.Pose
    let mirrored: Bool
    @State private var waves = 0
    @State private var hops = 0

    var body: some View {
        let settled = pose == .lounging || pose == .sleep
        image
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: width, height: height)
            .scaleEffect(x: 1, y: settled ? 0.9 : 1, anchor: .bottom)
            .chatMotion(.standard, value: settled)
            .keyframeAnimator(initialValue: 0.0, trigger: waves) { content, angle in
                content.rotationEffect(.degrees(angle), anchor: .bottom)
            } keyframes: { _ in
                CubicKeyframe(8, duration: 0.15)
                CubicKeyframe(-8, duration: 0.2)
                CubicKeyframe(6, duration: 0.2)
                CubicKeyframe(0, duration: 0.15)
            }
            .keyframeAnimator(initialValue: 0.0, trigger: hops) { content, lift in
                content.offset(y: -lift)
            } keyframes: { _ in
                // Desktop's leap: 460 ms (`decide.ts:27`).
                CubicKeyframe(height * 0.3, duration: 0.23)
                CubicKeyframe(0, duration: 0.23)
            }
            .scaleEffect(x: mirrored ? -1 : 1, y: 1)
            .onChange(of: pose) { _, next in
                if next == .wave { waves += 1 }
                if next == .jump { hops += 1 }
            }
    }
}
