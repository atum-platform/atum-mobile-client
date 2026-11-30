import AtumChat
import AtumDesign
import AtumNativeAPI
import CryptoKit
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

/// A companion's art from the pinned design export: the seam the exported
/// sprite sheets replace. Bundled pets are the Store's `pet/<slug>` stills
/// (`store-art.json`, desktop `src/assets/pets/<slug>-preview.webp`),
/// checked against the pinned digest before they are drawn. The export has no
/// sprite sheets yet (desktop `assets/pets/<slug>/spritesheet.webp` and
/// `pet.json`), and the phone has no route for a personal pet's bytes, so
/// those draw nothing. A sheet adds a `Kind` and its own rows; the stage,
/// engine and menu stay as they are.
@MainActor
enum AgentPetArt {
    struct Art {
        enum Kind { case still }

        let image: Image
        /// Width over height of the still.
        let aspect: CGFloat
        let kind: Kind

        /// The desktop rows (`pet.json`) this art can draw. A still has none
        /// of a sheet's frames: it walks by gliding and plays a wave, a hop
        /// and a settle as small cues; every other pose is the still itself.
        var stateRows: [String] {
            switch kind {
            case .still: ["idle", "running", "waving", "jumping", "lounging"]
            }
        }
    }

    /// Decoded once per slug for the stage's largest height at 3x.
    private static var cache = [String: Art?]()

    static func art(for asset: AgentPetProjection.AssetReference) -> Art? {
        guard case let .bundled(slug) = asset else { return nil }
        if let cached = cache[slug] { return cached }
        let art = load(slug)
        cache[slug] = art
        return art
    }

    private static func load(_ slug: String) -> Art? {
        guard let catalog = try? AtumStoreArtCatalog.load(), let item = catalog.items["pet/\(slug)"],
              let data = try? AtumDesign.data(for: item.resource) else { return nil }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == item.sha256,
              let source = UIImage(data: data), source.size.height > 0,
              let decoded = AtumAvatarArt.decode(data: data, pixelSide: AgentPetStage.decodePixelSide)
        else { return nil }
        return Art(image: decoded.image, aspect: source.size.width / source.size.height, kind: .still)
    }
}

/// Desktop `AgentPet` and `MatrixPetStage` (`pet/agent-pet.tsx:112-133`,
/// `pet/stage.tsx`) on the phone. The assistant's companion walks and loafs
/// along a lane the width of the chat column, standing on the composer, by
/// desktop's engine (`PetStageEngine`). The lane is part of the composer's
/// bar, so the transcript keeps the newest message above her and she never
/// covers the composer's controls. Only her body takes touches: a tap opens
/// her actions, a long press offers the same actions as desktop's right-click
/// menu. Loading, none, off (Hidden) and unavailable draw nothing and take
/// no room; nothing draws before the first read resolves. Reduce Motion
/// holds her still (desktop `still`), as does anything covering the chat.
struct AgentPetStage: View {
    let roomID: String
    let design: LiveDesign
    /// Something covers the chat (a sheet, a page, the message menu).
    var away = false
    /// The assistant is answering (desktop `usePetWork`: `working`).
    var working = false
    /// Changes whenever the person does something in the chat; it keeps her awake.
    var activity = 0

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
        VStack(spacing: 0) {
            if let reader, let companion, let art {
                AgentPetLane(roomID: roomID, reader: reader, companion: companion, art: art, design: design,
                             away: away, working: working, activity: activity, openStore: companions.openStore)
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
        var still: Bool
        var away: Bool
        var work: PetStageEngine.Work
    }

    /// Her leading edge in the lane; nil until the first beat places her.
    private(set) var x: CGFloat?
    private(set) var pose = PetStageEngine.Pose.idle
    private(set) var mirror = false
    private(set) var visible = false

    @ObservationIgnored private var model: PetStageModel?
    @ObservationIgnored private var input: Input?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var lastActive = 0.0
    @ObservationIgnored private var commandID = 0
    private let restKey: String
    private let origin = ContinuousClock.now

    /// Where each assistant's companion last rested, for this run of the app
    /// (desktop keeps it per agent in window storage, `rest.ts:42`).
    private static var rests = [String: Double]()

    init(restKey: String) {
        self.restKey = restKey
    }

    private var now: Double {
        let elapsed = (ContinuousClock.now - origin).components
        return Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
    }

    func update(_ next: Input) {
        guard next != input else { return }
        if model?.petWidth != next.petWidth || model?.stateRows != next.rows {
            remember()
            model = PetStageModel(petWidth: next.petWidth, stateRows: next.rows)
        }
        input = next
        beat()
    }

    /// A menu gesture (desktop `actions.ts:83`): the person was here.
    func command(_ action: PetStageEngine.Action) {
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
        guard var model, let input else { return }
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
        if state.motion == nil, state.visible {
            Self.rests[restKey] = PetStageModel.restFraction(state.x, world: world(input))
        }
        let next: Double? = if let motion = state.motion {
            motion.startedAt + motion.durationMs
        } else if let wake = state.wakeAt {
            // Reaching the sleep threshold is itself a beat (`stage.tsx:440`).
            min(wake, now + max(1, PetStageEngine.sleepAfterMs - idle))
        } else {
            nil
        }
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

/// The lane: her width of the column, her height, and her body in it.
private struct AgentPetLane: View {
    let reader: AgentPetReader
    let companion: AgentPetProjection.Companion
    let art: AgentPetArt.Art
    let design: LiveDesign
    let away: Bool
    let working: Bool
    let activity: Int
    let openStore: (@MainActor @Sendable (StoreSectionKind) -> Void)?

    @Environment(\.chatReducesMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var driver: AgentPetStageDriver
    @State private var actionsPresented = false

    init(roomID: String, reader: AgentPetReader, companion: AgentPetProjection.Companion, art: AgentPetArt.Art,
         design: LiveDesign, away: Bool, working: Bool, activity: Int,
         openStore: (@MainActor @Sendable (StoreSectionKind) -> Void)?) {
        self.reader = reader
        self.companion = companion
        self.art = art
        self.design = design
        self.away = away
        self.working = working
        self.activity = activity
        self.openStore = openStore
        _driver = State(initialValue: AgentPetStageDriver(restKey: roomID))
    }

    var body: some View {
        let height = AgentPetStage.height(scale: companion.scale)
        let width = height * art.aspect
        GeometryReader { proxy in
            let input = AgentPetStageDriver.Input(
                width: proxy.size.width, petWidth: width, rows: art.stateRows,
                // Desktop holds her still while her menu or picker is open (`stage.tsx:412`).
                still: reduceMotion || actionsPresented,
                away: away || scenePhase != .active,
                work: working ? .working : .idle)
            petButton(width: width, height: height)
                // Leading, so right-to-left languages walk her from the other side.
                .padding(.leading, driver.x ?? 0)
                .frame(maxWidth: .infinity, alignment: .leading)
                .opacity(driver.x != nil && driver.visible ? 1 : 0)
                .onAppear { driver.update(input) }
                .onChange(of: input) { _, next in driver.update(next) }
                .onChange(of: activity) { _, _ in driver.active() }
                .onDisappear { driver.stop() }
        }
        .frame(height: height)
    }

    private func petButton(width: CGFloat, height: CGFloat) -> some View {
        // Desktop's sprites face left; walking toward the trailing side mirrors her.
        let mirrored = driver.mirror != (layoutDirection == .rightToLeft)
        return Button {
            driver.active()
            actionsPresented = true
        } label: {
            AgentPetBody(art: art, width: width, height: height, pose: driver.pose, mirrored: mirrored)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(design.text(AssistantCardCopyKey.pet.rawValue))
        .accessibilityValue(companion.name)
        .accessibilityIdentifier("chat.pet")
        .contextMenu { actionButtons }
        .popover(isPresented: $actionsPresented, arrowEdge: .bottom) {
            AgentPetActionsPanel(design: design) { actionButtons }
                .presentationCompactAdaptation(.popover)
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

/// Her body. A still glides; the wave, hop and settle are its only poses.
private struct AgentPetBody: View {
    let art: AgentPetArt.Art
    let width: CGFloat
    let height: CGFloat
    let pose: PetStageEngine.Pose
    let mirrored: Bool
    @State private var waves = 0
    @State private var hops = 0

    var body: some View {
        let settled = pose == .lounging || pose == .sleep
        art.image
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
