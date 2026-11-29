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

    static let none = AssistantCompanions(reader: { _ in nil })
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

/// A companion's art from the pinned design export. Bundled pets are the
/// Store's `pet/<slug>` stills (`store-art.json`, desktop
/// `src/assets/pets/<slug>-preview.webp`), checked against the pinned digest
/// before they are drawn. The export carries no sprite sheets, and the phone
/// has no route for a personal pet's bytes, so those draw nothing.
@MainActor
enum AgentPetArt {
    struct Art {
        let image: Image
        /// Width over height of the still.
        let aspect: CGFloat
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
        return Art(image: decoded.image, aspect: source.size.width / source.size.height)
    }
}

/// Desktop `AgentPet` (`pet/agent-pet.tsx:112,122`) on the phone: the
/// assistant's selected companion stands on the composer, at desktop's
/// default landing (18 % in from the leading edge, `rest.ts:110`), drawn only
/// for a resolved companion with art. Loading, none, off and unavailable
/// draw nothing and take no room. She does not roam, so the stage reserves
/// her full height rather than covering the newest message. She arrives with
/// a short rise that Reduce Motion turns into a fade, and is one labelled
/// image to VoiceOver ("Pet", her name), never a control.
struct AgentPetStage: View {
    let roomID: String
    let design: LiveDesign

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
        let companion = reader?.value?.companion
        let art = companion.flatMap { AgentPetArt.art(for: $0.asset) }
        VStack(spacing: 0) {
            if let companion, let art {
                companionView(companion, art: art)
                    .chatMotionTransition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity)
        .chatMotion(.standard, value: companion?.id)
        .observeAgentPet(reader)
    }

    private func companionView(_ companion: AgentPetProjection.Companion, art: AgentPetArt.Art) -> some View {
        let height = Self.height(scale: companion.scale)
        let width = height * art.aspect
        return GeometryReader { proxy in
            art.image
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: width, height: height)
                .accessibilityElement()
                .accessibilityLabel(design.text(AssistantCardCopyKey.pet.rawValue))
                .accessibilityValue(companion.name)
                .accessibilityAddTraits(.isImage)
                .accessibilityIdentifier("chat.pet")
                // Leading, so right-to-left languages land her on the other side.
                .padding(.leading, max(0, (proxy.size.width - width) * 0.18))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: height)
        .allowsHitTesting(false)
    }
}
